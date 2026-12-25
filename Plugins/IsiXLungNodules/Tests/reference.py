"""Synthetic PyTorch reference. No network or DICOM files."""
import argparse
from pathlib import Path
import sys
import numpy as np
import torch
from dynamic_network_architectures.architectures.unet import ResidualEncoderUNet

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from prepare import read_checkpoint

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('archive', type=Path)
parser.add_argument('folder', type=Path)
mode = parser.add_mutually_exclusive_group()
mode.add_argument('--windows', action='store_true')
mode.add_argument('--full', action='store_true', help='Use the trained 128 x 192 x 192 input')
mode.add_argument('--volume', type=Path, help='Compare the detector on a local axial grid and a supplied crop box')
args = parser.parse_args()
torch.set_num_threads(2)
plan, state = read_checkpoint(args.archive)
kwargs = plan['configurations']['3d_fullres']['architecture']['arch_kwargs']
kwargs.update(conv_op=torch.nn.Conv3d, norm_op=torch.nn.InstanceNorm3d, nonlin=torch.nn.LeakyReLU)
net = ResidualEncoderUNet(input_channels=1, num_classes=3, deep_supervision=False, **kwargs)
net.load_state_dict(state, strict=True)
net.eval()
del state


def bound_convolutions(network):
    """Bound PyTorch CPU's im2col workspace by slicing only the output depth.

    Every slice sees its full input halo. Instance normalization and all other
    operations still act on the entire patch and use the original modules.
    """
    def tiled(module, x):
        stride = module.stride[0]
        kernel = module.kernel_size[0]
        pad = module.padding[0]
        assert module.dilation == (1, 1, 1) and module.padding_mode == 'zeros'
        depth = (x.shape[2] + 2 * pad - kernel) // stride + 1
        slab = max(1, (64 * 1024**2) // (x[0, :, 0].numel() * kernel**3 * x.element_size()))
        if depth <= slab:
            return module._conv_forward(x, module.weight, module.bias)
        result = None
        for start in range(0, depth, slab):
            stop = min(depth, start + slab)
            lo, hi = start * stride - pad, (stop - 1) * stride - pad + kernel
            part = x[:, :, max(0, lo):min(hi, x.shape[2])]
            if lo < 0 or hi > x.shape[2]:
                part = torch.nn.functional.pad(part, (0, 0, 0, 0, max(0, -lo), max(0, hi - x.shape[2])))
            out = torch.nn.functional.conv3d(part, module.weight, module.bias, module.stride,
                                              (0, *module.padding[1:]), module.dilation, module.groups)
            if result is None:
                result = out.new_empty(out.shape[:2] + (depth,) + out.shape[3:])
            result[:, :, start:stop] = out
        return result

    for module in network.modules():
        if isinstance(module, torch.nn.Conv3d):
            module.forward = tiled.__get__(module)


if args.full or args.volume:
    bound_convolutions(net)
args.folder.mkdir(parents=True, exist_ok=True)
if args.volume:
    from volume_reference import compare
    compare(net, args.volume, args.folder)
    sys.exit(0)
shape = (128,192,192) if args.full else (32,32,80) if args.windows else (64,64,64)
hu = np.random.default_rng(33).uniform(-1024,100,shape).astype('f')
image = (hu + np.float32(199105.703125)) / np.float32(13220217.0)
image.tofile(args.folder / 'input.f32')

def capture(name):
    def hook(_, __, output):
        output.permute(0,2,3,4,1).contiguous().numpy().tofile(args.folder / (name+'.f32'))
    return hook

if args.windows:
    # Independent dense accumulation on the full synthetic grid.
    z,y,x = np.mgrid[-16:16,-16:16,-32:32]
    weight = (10*np.exp(-0.5*((z/4)**2 + (y/4)**2 + (x/8)**2))).astype('f2').astype('f')
    weight[weight == 0] = weight[weight > 0].min()
    weight = weight[...,None]
    scores = torch.zeros((*shape,3), dtype=torch.float32)
    total = torch.zeros((*shape,1), dtype=torch.float32)
    half_scores = torch.zeros_like(scores, dtype=torch.half)
    half_total = torch.zeros_like(total, dtype=torch.half)
    weight = torch.from_numpy(weight).half()
    with torch.no_grad():
        for start in (0,16):
            region = slice(start,start+64)
            logits = net(torch.from_numpy(image[:,:,region])[None,None])[0]
            prediction = logits.permute(1,2,3,0)*weight
            scores[:,:,region] += prediction
            total[:,:,region] += weight
            half_scores[:,:,region] += prediction
            half_total[:,:,region] += weight
    torch.div(scores, total, out=scores)
    torch.div(half_scores, half_total, out=half_scores)
    delta = torch.abs(scores - half_scores.float()).amax(dim=-1)
    changed = scores.argmax(dim=-1) != half_scores.argmax(dim=-1)
    print('Half accumulation control', delta.max().item(), (delta > 0.02).sum().item(), changed.sum().item())
    scores.float().numpy().tofile(args.folder / 'logits.f32')
else:
    if not args.full:
        for i, stage in enumerate(net.encoder.stages):
            stage.register_forward_hook(capture('stage'+str(i)))
    with torch.no_grad():
        logits = net(torch.from_numpy(image)[None,None])
        capture('logits')(None, None, logits)
print('Reference ready', shape)
