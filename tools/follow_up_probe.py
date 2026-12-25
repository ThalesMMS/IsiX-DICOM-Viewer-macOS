"""Run the synthetic follow-up workflow in three independent app launches."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time

import native_app


def prepare(source, folder):
    clone = folder / 'FollowUp.app'
    subprocess.run(['cp', '-cR', source, clone], check=True)
    identifier = 'org.isix.qa.followup.' + folder.name
    subprocess.run(['plutil', '-replace', 'CFBundleIdentifier', '-string', identifier,
                    clone / 'Contents/Info.plist'], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', '--options', 'runtime',
                    '--entitlements', native_app.ROOT / 'build/Development/entitlements.plist', clone], check=True)
    name = 'FollowUpProbe'
    plugin = folder / (name + '.horosplugin')
    bundle = plugin / 'Contents'
    (bundle / 'MacOS').mkdir(parents=True)
    (bundle / 'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleExecutable=name, CFBundleIdentifier='org.isix.qa.' + name, CFBundleName=name,
        CFBundlePackageType='BNDL', CFBundleVersion='1.0', MenuTitles=[name],
        NSPrincipalClass=name, pluginType='Database')))
    subprocess.run(['xcrun', 'clang', '-bundle', '-fobjc-arc', '-framework', 'Cocoa',
                    Path(__file__).with_name('follow-up-probe.m'), '-o', bundle / 'MacOS' / name], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', plugin], check=True)
    return clone, plugin


def launch(clone, plugin, folder, files, index):
    result = folder / 'result.json'
    root = folder / 'database'
    home = str(folder / 'home')
    process = native_app.launch(root, folder / f'log-{index}.txt', [
        '-ApplePersistenceIgnoreState', 'YES', '-automaticWorkspaceSave', 'NO', '-automaticWorkspaceLoad', 'NO',
        '-COPYSETTINGS', 'NO', '-WebServerIsActive', 'NO', '-httpXMLRPCServer', 'NO',
        '-AppleLanguages', '(en)', '-AppleLocale', 'en_US', '-SAVEROIS', 'YES', '--LoadPlugin', str(plugin)],
        app=clone, environment={'HOME': home, 'CFFIXED_USER_HOME': home, 'ISIX_FOLLOW_OUTPUT': str(folder),
                                'ISIX_FOLLOW_REOPEN': str(index)})
    try:
        incoming = native_app.database_folder(root) / 'INCOMING.noindex'
        native_app.wait_for(lambda: incoming.is_dir() or process.poll() is not None, 90)
        if process.poll() is not None:
            raise RuntimeError('The isolated viewer failed to start')
        if not index:
            for file in files:
                temporary = incoming / f'.{file.name}.part'
                shutil.copyfile(file, temporary)
                os.rename(temporary, incoming / (file.parent.name + file.name))
        native_app.wait_for(lambda: process.poll() is not None or
                            (result.exists() and json.loads(result.read_text())['stage'] in ('done', 'failed')),
                            100, description='synthetic measurements')
        record = json.loads(result.read_text())
        if record['stage'] != 'done' or 'modalError' in record:
            raise AssertionError(record.get('error', record.get('modalError', record['stage'])))
        result.rename(folder / f'result-{index}.json')
        time.sleep(1)
        return record
    finally:
        native_app.stop(process, 5)


def verify(steps, reopened, expected):
    for record in (steps, reopened):
        for value in record.values():
            if isinstance(value, dict) and 'detail' in value:
                value['detail'] = value['detail'].replace(',', '.')
    prior, current, edited = (expected[k] for k in ('priorMM', 'currentMM', 'editedMM'))
    assert steps['clipboardMatched']
    for value in (expected['priorDate'], expected['currentDate'], f'{prior} mm', f'{current} mm', '+2 mm', '+20%'):
        assert value in steps['preview'], value
    track = steps['initial']['links'][0]['track']
    for key in ('renamed', 'removed', 'restored', 'pending', 'reviewed', 'undone', 'afterCopyUndo'):
        assert steps[key]['links'][0]['track'] == track, key
    for key in ('renamed', 'restored'):
        assert 'Edited focus' in steps[key]['records'][1] and '+20.00%' in steps[key]['detail']
    assert 'Source unavailable' in steps['removed']['records'][1]
    for key in ('pending', 'undone'):
        assert 'Pending review' in steps[key]['records'][1] and 'Δ' not in steps[key]['detail']
    assert f'+{edited - prior}.000 mm' in steps['reviewed']['detail']
    assert steps.get('placed') == 1, steps['copyRefusal']
    assert 'Pending review' in steps['copied']['records'][2]
    copy = steps['copied']['links'][1]
    assert copy['track'] == track and copy['pending']
    event = copy['derivation']
    assert event['matrix'] == [int(i % 5 == 0) for i in range(16)]
    assert len(steps['afterCopyUndo']['links']) == 1
    for moment in (steps['choice'], reopened['reopened']):
        link = moment['links'][0]
        assert link['track'] == track and link['report']['kind'] == 'longAxis'
        assert link['report']['category'] == 'target' and link['priorReport']['kind'] == 'longAxis'
    assert '+40.00%' in reopened['reopened']['detail']
    assert 'SD → SD' in steps['assessment'] and 'nadir 10 mm' in steps['assessment']
    assert 'Pending review' in steps['assessmentStatus']
    assert reopened['assessment'] == steps['assessment']
    assert 'Source changed' in reopened['assessmentStatus']
    assert reopened['gspsReapplied'] and reopened['received']
    assert reopened['frameChecks'] == 3


def documents(folder, manifest, reopened):
    from pydicom import dcmread
    previous = None
    for index, mm in [(1, 12), (2, 14)]:
        sr = dcmread(folder / f'sr-{index}.dcm')
        group = sr.ContentSequence[2].ContentSequence[0].ContentSequence
        shape = group[2].ContentSequence[0]
        assert abs(group[2].MeasuredValueSequence[0].NumericValue - mm) < 0.0001
        assert list(shape.GraphicData) == [6,16,6 + mm,16]
        if previous:
            assert previous[0] == group[1].UID
            prior = sr.PredecessorDocumentsSequence[0].ReferencedSeriesSequence[0].ReferencedSOPSequence[0]
            assert prior.ReferencedSOPInstanceUID == previous[1]
        previous = (group[1].UID, sr.SOPInstanceUID)
    pr = dcmread(folder / 'state.dcm')
    line = pr.GraphicAnnotationSequence[0].GraphicObjectSequence[0]
    assert line.GraphicType == 'POLYLINE' and list(line.GraphicData) == [6,16,20,16]
    # A fit into a non-square view can have negative SL corners. Read
    # these separately as signed coordinates as specified by PS3.3 C.10.4.
    fitted = dcmread(folder / 'fitted.dcm')
    for state in (fitted, pr):
        area = state.DisplayedAreaSelectionSequence[0]
        assert area[0x00700052].VR == 'SL' and area[0x00700053].VR == 'SL'
        for first, last in zip(area.DisplayedAreaTopLeftHandCorner, area.DisplayedAreaBottomRightHandCorner):
            assert first < last and first < 32 and last > 0
        assert list(state.GraphicAnnotationSequence[0].GraphicObjectSequence[0].GraphicData) == [6,16,20,16]
    sop = shape.ContentSequence[0].ReferencedSOPSequence[0].ReferencedSOPInstanceUID
    assert pr.ReferencedSeriesSequence[0].ReferencedImageSequence[0].ReferencedSOPInstanceUID == sop
    assert reopened['navigated'] in (7, 8)
    assert sop in manifest['series']['fixed']['sopInstanceUIDs']
    frames = [f'frame-{i}.dcm' for i in (1,2,3)]
    references = []
    for file in frames:
        state = dcmread(folder / file)
        image = state.GraphicAnnotationSequence[0].ReferencedImageSequence[0]
        assert image.ReferencedSOPInstanceUID == dcmread(folder / 'ct3.dcm').SOPInstanceUID
        references.append(int(image.ReferencedFrameNumber))
    assert sorted(references) == [1,2,3]
    for file in ('sr-1.dcm', 'sr-2.dcm', 'state.dcm', 'incoming-1.dcm', *frames):
        subprocess.run([native_app.ROOT / 'Binaries/dciodvfy', folder / file], check=True)


def run(app, fixture, output):
    manifest = json.loads((fixture / 'manifest.json').read_text())
    if not manifest.get('followUp') or manifest.get('synthetic') is not True or manifest['patientID'] != 'SYNTHETIC-378':
        raise ValueError('Use the synthetic registration generator with --follow-up')
    files = sorted(fixture.glob('series-*/*.dcm'))
    assert len(files) == 48
    for file in files:
        assert not file.is_symlink() and file.resolve().is_relative_to(fixture)
        assert hashlib.sha256(file.read_bytes()).hexdigest() == manifest['sha256'][str(file.relative_to(fixture))]
    output.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix='case-', dir=output))
    (folder / 'home' / 'Library' / 'Preferences').mkdir(parents=True)
    print(folder, flush=True)
    shutil.copyfile(fixture / 'manifest.json', folder / 'manifest.json')
    from follow_up_documents import viewer_fixture
    multi = viewer_fixture(folder, fixture)
    manifest['multiSeries'] = multi.SeriesInstanceUID
    (folder / 'manifest.json').write_text(json.dumps(manifest))
    files.append(folder / 'ct3.dcm')
    clone, plugin = prepare(app, folder)
    initial = launch(clone, plugin, folder, files, 0)
    reopened = launch(clone, plugin, folder, files, 1)
    verify(initial, reopened, manifest['followUp'])
    documents(folder, manifest, reopened)
    received = launch(clone, plugin, folder, files, 2)
    assert received['endpoints'] == [2.5, 4.5, 12.5, 4.5]
    print('Reviewed, edited, copied, undone and reopened the synthetic CT measurements.')
