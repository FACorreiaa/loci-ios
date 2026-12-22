"""Frames the screens from capture.sh for the App Store: frame.py <work dir>"""
import os
import pathlib
import shutil
import subprocess
import sys

R = os.path.abspath(sys.argv[1])
os.makedirs(f'{R}/out', exist_ok=True)
os.makedirs(f'{R}/frame', exist_ok=True)
FONT = pathlib.Path(__file__).resolve().parents[2] / 'loci/loci/Resources/Fonts/Outfit.ttf'
shutil.copy(FONT, f'{R}/frame/Outfit.ttf')
C='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
# name, raw, verb, line on iPhone, line on iPad, inset per device: (x,y,w,h) in screenshot pixels, top of the card on the canvas
J=[('01','plan','plan','PLAN','Any city trip<br>in seconds','Any city trip in seconds',{}),
('02','dodge','results','DODGE','Closed museums<br>&amp; bad weather','Closed museums &amp; bad weather',{'iphone':((60,1850,1140,480),2130,'#fff')}),
('03','walk','day','WALK','Your day,<br>stop by stop','Your day, stop by stop',{}),
('04','pickup','pick','PICK UP','Where you<br>left off','Where you left off',{'iphone':((60,950,1200,330),1440,'#FCF7F0'),'ipad':((30,670,1200,250),1070,'#FCF7F0')}),
('05','compare','compare','COMPARE','Cities before<br>you book','Cities before you book',{'iphone':((60,2070,1200,560),2215,'#F9F3EA')}),
('06','keep','keep','KEEP','Every trip<br>in one place','Every trip in one place',{})]
D={'iphone':(1320,2868,1320,2868,1040,720,250,104,150),'ipad':(2064,2752,2064,2752,1640,600,250,104,60)}
for d,(W,H,sw,sh,pw,top,vs,ls,rad) in D.items():
  for n,slug,raw,verb,l1,l2,ins in J:
    b=26 if d=='iphone' else 34; k=pw/sw; line=l1 if d=='iphone' else l2
    v=vs if len(verb)<7 or d=='ipad' else 230
    card=''
    if d in ins:
      (x,y,w,h),ct,bg=ins[d]; cw=W-120-56; z=cw/w
      card=f'<div class=card style="top:{ct}px;left:60px;width:{cw}px;box-sizing:content-box;border:28px solid {bg};height:{h*z:.0f}px;background-origin:padding-box;background-clip:padding-box;background-image:url(raw/{d}-{raw}.png);background-size:{sw*z:.1f}px;background-position:-{x*z:.1f}px -{y*z:.1f}px"></div>'
    open(f'{R}/f-{d}-{n}.html','w').write(f'''<meta charset=utf8><style>
@font-face{{font-family:Outfit;src:url(frame/Outfit.ttf);font-weight:100 900}}
*{{margin:0;box-sizing:border-box}} body{{width:{W}px;height:{H}px;overflow:hidden;position:relative;font-family:Outfit;text-align:center;background:radial-gradient(120% 60% at 50% 20%,#1B222D,#11161D)}}
h1{{font-size:{v}px;line-height:1;font-weight:800;color:#F47B5E;padding-top:{110 if d=="iphone" else 90}px;letter-spacing:-.01em}}
p{{font-size:{ls}px;line-height:1.08;font-weight:600;color:#F7F2EA;margin-top:22px}}
.ph{{position:absolute;top:{top}px;left:{(W-pw)/2-b}px;width:{pw+2*b}px;height:{sh*k+2*b:.0f}px;background:#000;border-radius:{rad+b}px;padding:{b}px;box-shadow:0 0 0 4px #3a4350,0 40px 120px #000a}}
.ph img{{width:100%;border-radius:{rad}px;display:block}}
.isl{{position:absolute;left:50%;top:{b+34}px;width:{pw*.29:.0f}px;height:{pw*.085:.0f}px;margin-left:-{pw*.145:.0f}px;border-radius:99px;background:#000}}
.card{{position:absolute;border-radius:52px;background-repeat:no-repeat;box-shadow:0 30px 90px #000b,0 0 0 2px #0002}}
</style><h1>{verb}</h1><p>{line}</p><div class=ph><img src=raw/{d}-{raw}.png>{'<div class=isl></div>' if d=='iphone' else ''}</div>{card}''')
def shot(html,out,W,H):
    return subprocess.Popen([C,'--headless=new','--hide-scrollbars','--force-device-scale-factor=1',f'--user-data-dir={R}/prof-{os.path.basename(out)}',f'--window-size={W},{H}',f'--screenshot={out}',f'file://{html}'],stdout=-3,stderr=-3)
P=[]
for d,(W,H,*_) in D.items():
  for n,slug,*_ in J: P.append(shot(f'{R}/f-{d}-{n}.html',f'{R}/out/{n}_{d}_{slug}.png',W,H))
  for p in P: p.wait()
  P=[]
open(f'{R}/o.html','w').write('<body style="margin:0;background:#777">'+''.join('<div style="display:flex;gap:10px;margin-bottom:10px">'+''.join(f'<img src=out/{n}_{d}_{s}.png width=420>' for n,s,*_ in J)+'</div>' for d in D))
shot(f'{R}/o.html',f'{R}/overview.png',2570,1500).wait()
