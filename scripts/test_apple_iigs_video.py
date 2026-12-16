#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Check IIgs native borders, PAL/NTSC row mapping, stride and field rejection."""
import argparse
from pathlib import Path
import hashlib
import json
import os
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir',type=Path,default=ROOT/'build/apple-iigs-video-tests')
    args=parser.parse_args()
    build=args.build_dir.resolve()
    build.mkdir(parents=True,exist_ok=True)
    runtime=Path(os.environ.get('MULTITINI_UCRT_BIN','C:/msys64/ucrt64/bin'))
    compiler=str(runtime/'iverilog.exe') if os.name=='nt' else 'iverilog'
    simulator=str(runtime/'vvp.exe') if os.name=='nt' else 'vvp'
    guard=[sys.executable,str(ROOT/'scripts/run_native_tool.py'),'--'] if os.name=='nt' else []
    sources=['hdl/board/multitini_apple_iigs_video_normalizer.sv',
             'hdl/sim/tb_apple_iigs_video_normalizer.sv']
    crt=['hdl/core/apple_iigs/multitini_apple_iigs_crt.sv','hdl/sim/tb_apple_iigs_crt.sv']
    tracked=sources+crt+['scripts/test_apple_iigs_video.py']
    hashes={p:hashlib.sha256((ROOT/p).read_bytes()).hexdigest() for p in tracked}
    image=build/'video.vvp'
    commands=[('crt-compile',[compiler,'-g2012','-Wall','-Wimplicit','-s','tb_apple_iigs_crt',
                              '-o','crt.vvp']+[str(ROOT/p) for p in crt]),
              ('crt-run',[simulator,'crt.vvp']),
              ('compile',[compiler,'-g2012','-Wall','-Wimplicit','-s','tb_apple_iigs_video_normalizer',
                          '-o',str(image)]+[str(ROOT/p) for p in sources]),
              ('run',[simulator,str(image)])]
    for name,command in commands:
        result=subprocess.run(guard+command,cwd=build,stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT,text=True,timeout=180)
        (build/(name+'.log')).write_text(result.stdout)
        marker={'run':'PASS IIgs native video:', 'crt-run':'PASS IIgs CRT:'}.get(name)
        if result.returncode or (marker and marker not in result.stdout):
            print(result.stdout)
            raise RuntimeError(name+' failed')
        if marker:print(result.stdout.strip())
    after={p:hashlib.sha256((ROOT/p).read_bytes()).hexdigest() for p in tracked}
    if after!=hashes:raise RuntimeError('Video inputs changed during verification')
    (build/'validation.json').write_text(json.dumps({'schema':1,'status':'PASS','passed':True,
        'source_sha256':hashes,'geometry':{'width':832,'height':496,'stride_pixels':832,
        'border_x':96,'border_source_rows':24,'row_duplication':2},
        'checked_frames':7,'checked_samples':2888704,'checked_active_pixels':1792000,
        'checked_border_pixels':1096704,'checked_padding_samples':0,
        'checks':['CRT 80256 pixels, both directions, rapid reversals and PAL restart',
        'Split C034 raster at stock speed, joins at frame x=288 and x=544, independent border and image taps',
        'native line colors in all four border bands','all 640x200 active pixels',
        'NTSC 494..511/250..479 and PAL 232..479 row mapping','no row padding',
        'missing pixels/lines reject fields','readiness/reset abort and fresh-field recovery',
        'bidirectional PAL/NTSC changes reject mixed fields']},indent=2)+'\n')
    return 0


if __name__=='__main__':
    raise SystemExit(main())
