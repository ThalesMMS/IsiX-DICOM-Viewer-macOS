#!/usr/bin/env python3
"""Evaluate a predeclared rigid CT registration on independently sampled fields.

Use Python 3.12, numpy==2.2.6 and SimpleITK==2.5.2. No patient input.
"""
import argparse
from dataclasses import dataclass
from itertools import product
import json
import math
import platform
import resource
import sys
import time

import numpy as np
import SimpleITK as sitk


SEED = 94573
LIMITS = dict(coverage=0.70, p95_mm=1, max_mm=2, orthonormality=1e-6, inverse_mm=1e-6)
METHOD = dict(library=sitk.Version_VersionString(), transform="Euler3D", initialization="geometry",
              metric="correlation", interpolation="linear", levels=[4, 2, 1], smoothing_mm=[2, 1, 0],
              optimizer="RegularStepGradientDescent", learningRate=2., minStep=.001,
              numberOfIterations=140, relaxationFactor=.6, gradientMagnitudeTolerance=1e-7)
EYE = np.eye(4)
PROBES = np.array(list(product((-26, -11, 4, 23), (-17, 6, 21), (-23, -3, 22))), dtype=float)
ANCHORS = np.array([[-18., -10, -12], [22., 8, -15], [8., 15, 11], [-19., 2, 26], [13., -11, 9]])


def rigid(angles=(0, 0, 0), offset=(0, 0, 0)):
    a, b, c = np.radians(angles)
    ca, cb, cc = np.cos((a, b, c))
    sa, sb, sc = np.sin((a, b, c))
    matrix = EYE.copy()
    matrix[:3, :3] = [[cb*cc, sa*sb*cc-ca*sc, ca*sb*cc+sa*sc],
                      [cb*sc, sa*sb*sc+ca*cc, ca*sb*sc-sa*cc], [-sb, sa*cb, ca*cb]]
    matrix[:3, 3] = offset
    return matrix


def apply(matrix, points):
    return np.einsum("ij,kj->ik", points, matrix[:3, :3]) + matrix[:3, 3]


def ensure_rigid(matrix):
    assert np.isfinite(matrix).all()
    r = matrix[:3, :3]
    assert np.linalg.det(r) > 0 and np.max(abs(r.T @ r - np.eye(3))) < LIMITS["orthonormality"]
    inverse = np.linalg.inv(matrix)
    error = np.linalg.norm(apply(inverse, apply(matrix, PROBES)) - PROBES, axis=1)
    assert error.max() < LIMITS["inverse_mm"]


@dataclass(frozen=True)
class Grid:
    size: tuple = (64, 64, 64)
    spacing: tuple = (1.8, 1.8, 1.8)
    rotation: tuple = (0, 0, 0)
    center: tuple = (0, 0, 0)

    @property
    def basis(self):
        return rigid(self.rotation)[:3, :3]

    @property
    def origin(self):
        return self.center - self.basis @ ((np.array(self.size) - 1) * self.spacing / 2)

    def xyz(self, step):
        indices = np.indices(self.size[::-1])[:, ::step, ::step, ::step].reshape(3, -1).T[:, ::-1]
        return self.origin + np.einsum("ij,kj->ik", indices * self.spacing, self.basis)

    def contains(self, xyz):
        index = np.einsum("ij,jk->ik", xyz - self.origin, self.basis) / self.spacing
        return np.all((index >= -.5) & (index < np.array(self.size)-.5), axis=1)


STANDARD = Grid()
THICK = Grid((80, 72, 32), (1.45, 1.6, 3.6), (5, 7, 9))


def overlap(a, b, transform):
    # Sample the centers of cells of each grid in physical units.
    return min(b.contains(apply(np.linalg.inv(transform), a.xyz(2))).mean(),
               a.contains(apply(transform, b.xyz(2))).mean())


def field(points, contrast):
    x, y, z = points.T
    # An elliptical body, two low-density regions, asymmetric soft tissue,
    # bone and repeated dense structures. The estimator sees only samples.
    body = ((x/41)**2 + (y/36)**2) <= 1
    value = np.where(body, 45., -990.)
    value += 620 * np.exp(-((x/6)**2 + ((y-21)/5)**2)) * (.75 + .25 * np.cos(z*.52))
    for cx, cy, cz, a, b, c, intensity in (
            (-18, -6, 3, 12, 19, 33, -790), (16, -5, 0, 13, 17, 30, -810),
            (-4, -17, 12, 9, 11, 11, 54), (9, 11, -16, 4, 6, 7, 200 * contrast)):
        radius = ((x-cx)/a)**2 + ((y-cy)/b)**2 + ((z-cz)/c)**2
        value += np.where(radius <= 1, intensity, 0.)
    return value


def image(grid, truth, contrast, noise, rng):
    xyz = apply(truth, grid.xyz(1))
    volume = field(xyz, contrast) + rng.normal(0, noise, len(xyz))
    return volume.astype(np.float32).reshape(grid.size[::-1])


def scores(matrix, truth):
    ensure_rigid(matrix)
    target = apply(truth, PROBES)
    error = np.linalg.norm(apply(matrix, PROBES) - target, axis=1)
    inverse_error = np.linalg.norm(apply(np.linalg.inv(matrix), target) - PROBES, axis=1)
    np.testing.assert_allclose(error, inverse_error, atol=LIMITS["inverse_mm"])
    delta = matrix[:3, :3] @ truth[:3, :3].T
    angle = math.degrees(math.acos(np.clip((np.trace(delta) - 1)/2, -1, 1)))
    return dict(median_mm=float(np.median(error)), p95_mm=float(np.percentile(error, 95)), max_mm=float(error.max()),
                rotation_deg=angle, translation_mm=float(np.linalg.norm(matrix[:3, 3]-truth[:3, 3])))


def landmarks(moving, fixed):
    x, y = moving.mean(axis=0), fixed.mean(axis=0)
    u, _, vt = np.linalg.svd(np.einsum("ij,ik->jk", moving - x, fixed - y))
    result = EYE.copy()
    result[:3, :3] = vt.T @ u.T
    result[:3, 3] = y - result[:3, :3] @ x
    return result


def cases():
    return [
        ("identity", STANDARD, STANDARD, EYE, 1., 0),
        ("translation", STANDARD, STANDARD, rigid(offset=(15, 3, -4)), 1., 4),
        ("rotation", STANDARD, STANDARD, rigid((8, -6, 10)), 1., 10),
        ("oblique", STANDARD, THICK, rigid((3, 7, -5), (7, -4, 9)), 1.5, 15),
        ("thick", THICK, THICK, rigid((-8, -9, 4), (-4, 7, 15)), 2., 35),
        ("boundary", THICK, STANDARD, rigid((10, 10, -10), (9, -5, -10)), .4, 48),
    ]


def baseline(items):
    results = []
    for name, fixed, moving, truth, _, _ in items:
        coverage = overlap(fixed, moving, truth)
        assert coverage >= LIMITS["coverage"], (name, coverage)
        controls = {}
        for method, solve in (
                ("identity", lambda: EYE.copy()),
                ("geometry", lambda: rigid(offset=np.subtract(fixed.center, moving.center))),
                ("landmarks", lambda: landmarks(ANCHORS, apply(truth, ANCHORS)))):
            start = time.perf_counter()
            matrix = solve()
            elapsed = time.perf_counter() - start
            controls[method] = dict(seconds=elapsed, **scores(matrix, truth))
        assert controls["landmarks"]["max_mm"] < 1e-9
        results.append(dict(name=name, coverage=coverage, controls=controls))
    return results


def itk_image(grid, array):
    result = sitk.GetImageFromArray(array)
    result.SetOrigin(grid.origin)
    result.SetSpacing(grid.spacing)
    result.SetDirection(grid.basis.ravel())
    return result


def estimate(fixed, moving, generation, current, cancel=lambda: False):
    fg, fa = fixed
    mg, ma = moving
    for grid, data in (fixed, moving):
        if (data.shape != grid.size[::-1] or not np.isfinite(grid.spacing).all()
                or min(grid.spacing) <= 0 or not np.isfinite(grid.basis).all()
                or not np.isfinite(grid.origin).all()):
            return dict(state="refused", reason="geometry")
        if not np.isfinite(data).all() or np.ptp(data) == 0:
            return dict(state="refused", reason="invalid or uniform")
        for axis in range(3):
            if any(np.array_equal(data, np.roll(data, period, axis=axis)) for period in (1, 2, 4, 8)):
                return dict(state="refused", reason="repeating structure")
    if overlap(fg, mg, EYE) < LIMITS["coverage"]:
        return dict(state="refused", reason="insufficient initial overlap")
    fixed_image, moving_image = itk_image(fg, fa), itk_image(mg, ma)
    start = sitk.CenteredTransformInitializer(fixed_image, moving_image, sitk.Euler3DTransform(),
                                               sitk.CenteredTransformInitializerFilter.GEOMETRY)
    registration = sitk.ImageRegistrationMethod()
    registration.SetMetricAsCorrelation()
    registration.SetMetricSamplingStrategy(registration.NONE)
    registration.SetInterpolator(sitk.sitkLinear)
    registration.SetOptimizerAsRegularStepGradientDescent(**{
        key: METHOD[key] for key in ("learningRate", "minStep", "numberOfIterations",
                                      "relaxationFactor", "gradientMagnitudeTolerance")})
    registration.SetOptimizerScalesFromPhysicalShift()
    registration.SetShrinkFactorsPerLevel(METHOD["levels"])
    registration.SetSmoothingSigmasPerLevel(METHOD["smoothing_mm"])
    registration.SmoothingSigmasAreSpecifiedInPhysicalUnitsOn()
    registration.SetInitialTransform(start, inPlace=False)
    iterations = 0
    cancelled = False

    def progress():
        nonlocal iterations, cancelled
        iterations += 1
        if cancelled or cancel():
            cancelled = True
            registration.StopRegistration()

    registration.AddCommand(sitk.sitkIterationEvent, progress)
    try:
        output = registration.Execute(fixed_image, moving_image)
    except RuntimeError as exc:
        return dict(state="failed", reason=str(exc).splitlines()[-1])
    if cancelled or current() != generation:
        return dict(state="cancelled", reason="cancelled" if cancelled else "superseded", iterations=iterations)
    # ITK returns fixed to moving. The host's convention is the inverse.
    backward = output.GetInverse()
    matrix = EYE.copy()
    matrix[:3, 3] = backward.TransformPoint((0., 0., 0.))
    matrix[:3, :3] = (np.array([backward.TransformPoint(p) for p in np.eye(3)]) - matrix[:3, 3]).T
    ensure_rigid(matrix)
    np.testing.assert_allclose(apply(np.linalg.inv(matrix), PROBES),
                               [output.TransformPoint(p) for p in PROBES], atol=LIMITS["inverse_mm"], rtol=0)
    coverage = overlap(fg, mg, matrix)
    metric = registration.GetMetricValue()
    if coverage < LIMITS["coverage"] or not math.isfinite(metric):
        return dict(state="refused", reason="invalid fit", coverage=coverage)
    return dict(state="completed", reason=registration.GetOptimizerStopConditionDescription(),
                iterations=iterations, correlation_objective=metric, coverage=coverage, transform=matrix.tolist())


def inputs(item, seed):
    _, fixed, moving, truth, contrast, noise = item
    rng = np.random.default_rng(seed)
    return (fixed, image(fixed, EYE, 1., noise, rng)), (moving, image(moving, truth, contrast, noise, rng))


def trial(item, seed, reverse=False):
    name, _, _, truth, _, _ = item
    fixed, moving = inputs(item, seed)
    if reverse:
        fixed, moving = moving, fixed
        truth = np.linalg.inv(truth)
    coverage = overlap(fixed[0], moving[0], truth)
    assert coverage >= LIMITS["coverage"]
    start = time.perf_counter()
    answer = estimate(fixed, moving, (1, 0), lambda: (1, 0))
    seconds = time.perf_counter() - start
    if answer["state"] == "completed":
        answer.update(scores(np.array(answer["transform"]), truth))
    passed = (answer["state"] == "completed" and answer["p95_mm"] <= LIMITS["p95_mm"]
              and answer["max_mm"] <= LIMITS["max_mm"])
    return dict(name=name, seconds=seconds, passed=bool(passed), true_coverage=coverage, **answer)


def regressions():
    # Frozen after the primary cases. No optimizer or metric is adjusted.
    extra = [
        ("reverse", STANDARD, THICK, rigid((4, 3, -1), (-4, 8, 6)), .9, 9),
        ("inverted", STANDARD, Grid(rotation=(0, 0, 180)), rigid((3, -5, 7), (1, 6, -3)), .9, 21),
        ("crop", THICK, Grid((60, 60, 56), (1.8, 1.8, 1.8), (2, 1, 0), (4, -3, 6)),
         rigid((1, -2, 5), (3, 2, -6)), 1.1, 18),
    ]
    held = [trial(item, SEED+101+i, reverse=i == 0) for i, item in enumerate(extra)]
    fixed, moving = inputs(cases()[1], SEED+120)
    source = moving[1]
    invalid = source.copy()
    invalid[0, 0, 0] = np.nan
    controls = {}
    for name, grid, array in (
            ("uniform", STANDARD, np.ones_like(source)),
            ("periodic", STANDARD, np.tile(source[:, :, :4], (1, 1, 16))),
            ("nonfinite", STANDARD, invalid),
            ("geometry", Grid(spacing=(1, 0, 2)), source),
            ("overlap", Grid(center=(65, 0, 0)), source)):
        response = estimate(fixed, (grid, array), (1, 0), lambda: (1, 0))
        assert response["state"] == "refused" and "transform" not in response
        controls[name] = response
    for name, next_id in (("cancel", (1, 0)), ("late-phase", (1, 1)), ("late-series", (2, 0))):
        response = estimate(fixed, moving, (1, 0), lambda: next_id, lambda: name == "cancel")
        assert response["state"] == "cancelled" and "transform" not in response
        controls[name] = response
    # An extreme physical shift is intentionally outside the capture domain.
    outside = ("outside", STANDARD, STANDARD, rigid((20, 0, -15), (32, -18, 0)), 1., 10)
    response = estimate(*inputs(outside, SEED+121), (1, 0), lambda: (1, 0))
    if response["state"] == "completed":
        response.update(scores(np.asarray(response.pop("transform")), outside[3]))
        response["state"] = "failed" if response["max_mm"] > LIMITS["max_mm"] else "outside domain"
    controls["outside"] = response
    for value in (np.inf, np.nan, 1.05, -1.):
        corrupt = EYE.copy()
        corrupt[0, 0] = value
        try:
            ensure_rigid(corrupt)
        except AssertionError:
            continue
        raise ValueError("Accepted a non-rigid matrix")
    return held, controls


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", action="store_true")
    args = parser.parse_args()
    assert sitk.Version_VersionString() == "2.5.2" and np.__version__ == "2.2.6"
    sitk.ProcessObject_SetGlobalDefaultNumberOfThreads(1)
    result = dict(python=sys.version, os=platform.platform(), numpy=np.__version__, seed=SEED,
                  limits=LIMITS, method=METHOD, baseline=baseline(cases()))
    if not args.baseline:
        result["trials"] = [trial(case, SEED+i) for i, case in enumerate(cases())]
        result["reserved"], result["controls"] = regressions()
        result["adopt"] = all(case["passed"] for case in result["trials"] + result["reserved"])
        result["peak_RSS_bytes"] = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * (1 if sys.platform == "darwin" else 1024)
    print(json.dumps(result, indent=2, allow_nan=False))
