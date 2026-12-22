"""Compare two Totori checks builds on real files. Requires macOS, Swift, ffmpeg and cwebp."""
import argparse
import json
from pathlib import Path
import re
from statistics import median
from subprocess import check_output, run
from tempfile import TemporaryDirectory


def fixtures(root, documents=False):
    def ff(*args):
        run(['ffmpeg', '-loglevel', 'error', '-nostdin', *args], cwd=root, check=True)
    ff('-f', 'lavfi', '-i', 'testsrc2=s=3840x2160,noise=alls=8:all_seed=17', '-frames:v','1','chart.png')
    ff('-i', 'chart.png', '-q:v', '2', 'chart.jpg')
    ff('-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=24:duration=3', '-f','lavfi',
       '-i','sine=duration=3', '-c:v','libx264','-preset','veryfast','clip.mp4')
    ff('-f','lavfi','-i','sine=duration=10','tone.wav')
    for i in range(4 if documents else 0):
        text = root / f'文档{i}.txt'
        text.write_text(f'第 {i} 份文档\n' * (5 + 40*i))
        run(['textutil', '-convert','docx',text],check=True)
    run(['swift','-'], input=b"""
import CoreGraphics
import Foundation
var box = CGRect(x: 0, y: 0, width: 595, height: 842)
let c = CGContext(URL(fileURLWithPath: "pages.pdf") as CFURL, mediaBox: &box, nil)!
for n in 1...12 {
    c.beginPDFPage(nil)
    for i in 1...300 {
        c.setFillColor(red: CGFloat(i % 7)/7, green: CGFloat(n)/12, blue: 0.5, alpha: 0.65)
        c.fillEllipse(in: CGRect(x: i*31%550, y: i*41%790, width: 34, height: 49))
    }
    c.endPDFPage()
}
c.closePDF()
""", cwd=root, check=True)


cases = [('chart.jpg','jpg',1600), ('chart.jpg','png',1600), ('chart.png','webp',0),
         ('clip.mp4','png',0), ('clip.mp4','mp3',0), ('tone.wav','flac',0),
         ('clip.mp4','mkv',0), ('pages.pdf','png',0), ('chart.jpg','png',0)]


def convert(binary, root, case, out):
    name, ext, side = case
    args = [binary,'--convert',root/name,ext,out]
    if side:
        args += ['--max-side',str(side)]
    if name == 'docs':
        args = [binary, '--bench-pages', out, *sorted(root.glob('*.docx'))]
    log = check_output(args, text=True, timeout=180)
    elapsed = float(re.search(r'（([0-9.]+) 秒）',log)[1]) * 1000
    files = sorted(p for p in out.rglob('*') if p.is_file())
    if name == 'docs':
        if len(files) < 4 or 'hits=' not in log:
            raise ValueError(log)
    elif len(files) != (12 if name.endswith('.pdf') else 1):
        raise ValueError(log)
    hits = int(re.search(r'hits=(\d+)',log)[1]) if name == 'docs' else None
    return elapsed, files, hits


def decoded(path):
    return check_output(['ffmpeg','-v','error','-xerror','-i',path,'-map','0','-f','framemd5','-'])


def compare(binaries, root, rounds):
    for case in cases:
        times = [[], []]
        hits = [None, None]
        for n in range(rounds + 1):
            with TemporaryDirectory(dir=root) as tmp:
                outputs = [None,None]
                for i in (n % 2, 1 - n % 2):
                    elapsed, outputs[i], hits[i] = convert(binaries[i], root, case, Path(tmp)/str(i))
                    if n:
                        times[i].append(elapsed)
                if len(outputs[0]) != len(outputs[1]):
                    raise ValueError(f'page count differs: {case}')
                for a,b in zip(*outputs):
                    if a.name != b.name or not a.stat().st_size or not b.stat().st_size:
                        raise ValueError((a,b))
                    if (not n or a.read_bytes() != b.read_bytes()) and decoded(a) != decoded(b):
                        raise ValueError(f'decoded frames differ: {case} {a.name}')
        old,new = map(median,times)
        print(json.dumps(dict(case=case, before_ms=old, after_ms=new, speedup=old/new, files=len(outputs[0]), hits=hits, samples=times)),flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('before',type=Path)
    parser.add_argument('after',type=Path)
    parser.add_argument('--rounds',type=int,default=5)
    parser.add_argument('--docs',action='store_true',help='also test LibreOffice with fonts.conf in both bundles')
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error('--rounds must be positive')
    if args.docs:
        cases.append(('docs','png',0))
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        fixtures(root, args.docs)
        compare([args.before.resolve(),args.after.resolve()],root,args.rounds)
