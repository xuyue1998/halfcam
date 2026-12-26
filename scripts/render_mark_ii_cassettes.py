"""Render the 135 cassette illustrations for the Mark II design prototype (macOS, Pillow + NumPy)."""
from functools import lru_cache
import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont


ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'docs/mark-ii/cassettes'
FONTS = Path('/System/Library/Fonts')
FACES = {
    'bold': ('HelveticaNeue.ttc', 1), 'regular': ('HelveticaNeue.ttc', 0),
    'light': ('HelveticaNeue.ttc', 7), 'heavy': ('HelveticaNeue.ttc', 9),
    'ital': ('Avenir Next.ttc', 9), 'black': ('Avenir Next.ttc', 8),
    'serif': ('Supplemental/Georgia Bold.ttf', 0), 'book': ('Supplemental/Georgia.ttf', 0),
    'narrow': ('Avenir Next Condensed.ttc', 8), 'mono': ('Menlo.ttc', 1),
    'din': ('Supplemental/DIN Condensed Bold.ttf', 0), 'slant': ('HelveticaNeue.ttc', 3)
}
WHITE = '#fffaf0'
BLACK = '#171617'
YELLOW = '#ffbb13'
RED = '#c51921'
GREEN = '#008b53'


@lru_cache(None)
def font(face):
    name, index = FACES[face]
    return ImageFont.truetype(str(FONTS / name), 170, index=index)


def text(im, box, word, color=BLACK, face='bold', rotation=0):
    """Fit the ink, not the font's line box. Coordinates are on the flat sleeve."""
    x, y, w, h = box
    f = font(face)
    l, t, r, b = f.getbbox(word)
    mask = Image.new('L', (r-l, b-t))
    ImageDraw.Draw(mask).text((-l, -t), word, font=f, fill=255)
    if rotation:
        mask = mask.rotate(rotation, expand=True)
    mask = mask.resize((w, h), Image.Resampling.LANCZOS)
    im.paste(color, (x, y, x+w, y+h), mask)


def code(draw, x, y, w, h, seed):
    rng = np.random.default_rng(seed)
    draw.rectangle((x, y, x+w, y+h), fill=WHITE)
    i = 4
    while i < h-6:
        j = int(rng.choice([1, 2, 2, 3, 5]))
        draw.rectangle((x+4, y+i, x+w-4, y+i+j), fill=BLACK)
        i += j + int(rng.choice([2, 3, 5]))


def label(key):
    """A quarter-turn of the cylinder is kept for the stock name and speed."""
    im = Image.new('RGB', (560, 480), WHITE)
    d = ImageDraw.Draw(im)
    rect = d.rectangle
    def line(y, h, fill):
        rect((0, y, 560, y+h-1), fill)
    def ink(x, y, w, h, word, color=BLACK, face='bold', turn=0):
        text(im, (x,y,w,h), word, color, face, turn)
    def fuji(y=34, light=True):
        ink(139,y,282,38,'FUJIFILM',WHITE if light else BLACK,'black')
        d.polygon([(230,y-6),(255,y-6),(244,y+5),(219,y+5)],fill='#de253b')
    def kodak(y=40, color=RED):
        ink(148,y,264,65,'Kodak',color,'bold')
    def footer(process, color=WHITE, bg=BLACK):
        line(416,64,bg)
        ink(144,431,274,21,process+'   /   135',color,'mono')
    if key.startswith('kodak_portra'):
        # The two push treatments are exposure instructions on the same 800 stock.
        speed = key.split('_')[2]
        tint = {'160':'#edc6a7','400':'#f6bd47','800':'#dd8543'}[speed]
        line(0,480,'#222022')
        rect((0,0,163,480),tint)
        rect((161,0,166,480),'#fcce60')
        ink(113,22,29,103,'NOTES',BLACK,'mono',-90)
        ink(190,46,32,316,'Color Negative Film',WHITE,'regular',-90)
        ink(247,34,83,292 if 'push' in key else 409,'PORTRA '+speed,WHITE,'regular',-90)
        ink(354,37,46,146,'Kodak',WHITE,'bold',-90)
        ink(354,194,44,248,'Professional',WHITE,'regular',-90)
        ink(418,294,20,130,'C-41   135',WHITE,'mono',-90)
        if 'push' in key:
            n = int(key[-1])
            sticker = Image.new('RGB',(322,85),'#ffdc48' if n==1 else '#f25a2a')
            text(sticker,(14,14,294,29),'PUSH  +'+str(n),BLACK,'mono')
            text(sticker,(64,52,193,20),f'EI  {800*2**n}',BLACK,'mono')
            im.paste(sticker.rotate(6,expand=True),(115,334),
                     Image.new('L',sticker.size,255).rotate(6,expand=True))
    elif key=='kodak_gold_200':
        line(0,480,'#ffcb28')
        d.ellipse((286,125,782,667),'#a14786')
        d.ellipse((-140,-400,442,366),'#ffcb28')
        kodak(46)
        ink(133,152,264,68,'GOLD',BLACK,'serif')
        ink(141,247,185,20,'COLOR NEGATIVE',BLACK,'narrow')
        ink(303,342,120,54,'200','#ffe966','black')
        ink(137,430,135,18,'135   C-41')
    elif key=='kodak_ultramax_400':
        line(0,480,'#1260a2')
        d.ellipse((-425,-90,528,700),YELLOW)
        d.ellipse((-403,-180,485,367),'#ffd345')
        kodak(45)
        ink(108,147,326,55,'UltraMax','#143669','ital')
        ink(155,246,234,98,'400','#123671','black')
        footer('C-41',YELLOW,'#114881')
    elif key=='kodak_ektar_100':
        line(0,480,'#cc1e21')
        line(0,104,YELLOW)
        ink(138,27,155,39,'Kodak',RED)
        ink(296,34,121,27,'PROFESSIONAL',BLACK,'narrow')
        line(123,128,'#951820')
        ink(111,151,336,77,'EKTAR',WHITE,'bold')
        ink(151,263,260,97,'100',WHITE,'black')
        ink(131,380,300,19,'COLOR NEGATIVE FILM',WHITE)
        footer('C-41',BLACK,YELLOW)
    elif key.startswith('fujifilm_'):
        accent,name,speed = {
            'fujifilm_provia_100f':('#26458f','PROVIA','100F'),
            'fujifilm_velvia_100':('#c62248','Velvia','100'),
            'fujifilm_xtra_400':('#009149','SUPERIA','400'),
            'fujifilm_c200':('#1874c2','FUJICOLOR','C200'),
            'fujifilm_pro_400h':('#255b51','PRO','400H'),
            'fujifilm_neopan_acros_100_ii':('#27272b','ACROS II','100')
        }[key]
        reversal='provia' in key or 'velvia' in key
        mono='neopan' in key
        line(0,480,'#e6e5de')
        line(0,118,GREEN if not mono else '#30833f')
        fuji()
        if mono:
            line(90,194,'#30833f')
            ink(149,95,254,34,'NEOPAN',WHITE,'regular')
            ink(158,144,244,111,speed,WHITE,'regular')
            ink(119,298,318,55,name,BLACK,'slant')
            ink(141,376,278,19,'BLACK & WHITE',BLACK)
            footer('B&W')
        elif 'xtra' in key or 'c200' in key:
            d.polygon([(0,82),(560,96),(560,295),(0,393)],fill=GREEN)
            d.polygon([(0,189),(560,113),(560,265),(0,345)],fill=accent)
            ink(107,130,338,46,name,WHITE,'ital')
            if 'xtra' in key:
                ink(211,195,154,34,'X-TRA','#fbdf31','ital')
            ink(148,257,264,92,speed,BLACK,'black')
            ink(143,372,267,20,'FUJICOLOR • DX',BLACK)
            footer('C-41',WHITE,accent)
        else:
            line(94,311,accent)
            line(101,7,'#eae9e3')
            ink(152,133,256,19,'PROFESSIONAL',WHITE,'mono')
            ink(107,177,348,74,name,WHITE,'ital' if 'velvia' in key else 'bold')
            ink(151,268,258,86,speed,WHITE,'regular')
            ink(137,371,286,19,'FUJICHROME' if reversal else 'FUJICOLOR',WHITE)
            footer('E-6' if reversal else 'C-41',BLACK,'#d0d2d2')
    elif key=='cinestill_800t':
        line(0,480,'#191a1c')
        d.polygon([(0,0),(167,0),(425,480),(232,480)],fill='#d61e27')
        d.polygon([(191,0),(199,0),(453,480),(445,480)],fill='#dad3c9')
        ink(100,63,353,61,'CineStill',WHITE,'black')
        ink(157,142,237,21,'COLOR FILM',WHITE,'mono')
        ink(115,209,336,108,'800T',WHITE,'narrow')
        ink(125,345,314,25,'TUNGSTEN',WHITE,'mono')
        footer('C-41')
    elif key.startswith('kodak_vision3') or key=='kodak_verita_200d':
        speed=key.split('_')[-1].upper()
        verita='verita' in key
        code35,accent={
          '50D':('5203','#148681'),'250D':('5207','#2cabb5'),
          '200T':('5213','#3455b1'),'500T':('5219','#8659ae'),'200D':('5206','#269a5b')
        }[speed]
        line(0,480,'#222224')
        line(0,96,YELLOW)
        ink(137,23,135,37,'Kodak',RED)
        ink(312,28,104,33,code35,BLACK,'din')
        ink(114,121,331,52,'VERITA' if verita else 'VISION3',WHITE,'black')
        line(199,147,accent)
        ink(122,218,317,105,speed,WHITE,'din')
        ink(143,367,271,24,'DAYLIGHT' if speed.endswith('D') else 'TUNGSTEN',WHITE,'mono')
        footer('ECN-2',YELLOW)
    elif key in ('kodak_ektachrome_100','kodak_kodachrome_64'):
        ekta='ekta' in key
        line(0,480,YELLOW)
        kodak(42)
        line(129,240,'#194777' if ekta else '#ba2523')
        ink(93,154,374,46,'EKTACHROME' if ekta else 'KODACHROME',WHITE,'narrow')
        ink(146,230,268,98,'E100' if ekta else '64',WHITE if ekta else YELLOW,'black')
        footer('E-6' if ekta else 'K-14',BLACK,YELLOW)
    elif key=='ilford_hp5_plus_400':
        line(0,480,'#f5f4ec')
        line(0,126,BLACK)
        ink(111,29,338,75,'ILFORD',WHITE,'black')
        ink(99,153,353,102,'HP5',BLACK,'black')
        line(270,61,GREEN)
        ink(170,278,224,44,'PLUS',WHITE,'ital')
        ink(159,348,242,45,'400',BLACK,'black')
        footer('B&W')
    elif key in ('kodak_tri_x_400','kodak_tmax_100'):
        trix='tri_x' in key
        line(0,480,BLACK)
        line(0,120,YELLOW)
        ink(137,26,159,41,'Kodak',RED)
        ink(134,78,282,19,'PROFESSIONAL',BLACK,'mono')
        line(143,117,YELLOW if trix else '#d4d4d3')
        ink(112,161,336,76,'TRI-X' if trix else 'T-MAX',BLACK,'black')
        ink(141,284,278,85,'400' if trix else '100',WHITE,'black')
        ink(140,381,280,20,'BLACK & WHITE',WHITE)
        footer('400TX' if trix else '100TMX',BLACK,YELLOW if trix else '#dededc')
    else:
        raise ValueError(key)
    # Narrow peripheral rebate with a bar code and the edge of the DX contact panel.
    code(d,31,80,52,286,sum(key.encode()))
    for i in range(6):
        for j in range(2):
            x=463+j*44; y=19+i*74
            rect((x,y,x+41,y+71),'#c6c6c1' if not i or (i+j)%3 else '#131313')
    return im


W,H = 592,700
Y,X = np.mgrid[:H,:W].astype('float32')
cx,cy,r=209,115,178
u = np.clip((X-cx)/r,-1,1)
z = np.sqrt(1-u*u)
noise = np.random.default_rng(135).normal(0,1,(H,W)).astype('float32')


def render(key):
    px=np.zeros((H,W,4),'float32')
    def fill(mask,rgb):
        px[mask,:3]=rgb[mask] if isinstance(rgb,np.ndarray) else rgb
        px[mask,3]=255
    def gray(mask,brightness):
        fill(mask,brightness[:,:,None]*np.array([.97,.98,1],dtype='float32'))
    def oval(y,radius,depth,levels):
        rho=np.sqrt(((X-cx)/radius)**2+((Y-y)/depth)**2)
        gray(rho<=1,np.interp(rho,[p[0] for p in levels],[p[1] for p in levels])*(1-.28*u))
    def cylinder(y0,y1,radius,depth,scale):
        t=(X-cx)/radius
        v=Y-depth*np.sqrt(np.clip(1-t*t,0,1))
        mask=(abs(t)<=1)&(v>=y0)&(v<y1)
        refl=np.interp(t,[-1,-.96,-.85,-.65,-.56,-.4,-.12,.35,.71,.9,.97,1],
                       [9,31,21,65,73,34,21,9,13,27,23,4])
        gray(mask,scale*refl)
    # Short unexposed leader, with a tapered return and actual punched-out holes.
    start=382
    base=Y-11*np.sin((X-start)/77)
    edge=554-198/(1+np.exp(-(X-464)/12))
    mask=(X>=start)&(X<575)&(base>=137)&(base<edge)
    for j in range(3):
        c=422+j*63
        hole=(np.maximum(0,abs(X-c)-7)**2+np.maximum(0,abs(base-163)-13)**2)<25
        mask &= ~hole
    mono='acros' in key or 'ilford' in key or 'tmax' in key or 'tri_x' in key
    leader=[76,72,67] if mono else [66,48,38] if 'vision' in key else [134,66,30]
    sheen=(.89+.15*np.sin((X-424)/44)-.23*Y/H+.23*np.exp(-((X-555)/16)**2))
    fill(mask,sheen[:,:,None]*leader)
    gray((X>=375)&(X<411)&(Y>119)&(Y<626),
         15+11*noise+47*np.exp(-((X-405)/2)**2)+15*np.exp(-((X-394)/4)**2))
    # Two rolled rims and a hollow winding spindle, lit from the upper left.
    cylinder(600,643,187,34,1.18)
    cylinder(630,637,187,34,.5)
    cylinder(640,644,185,34,1.6)
    cylinder(111,611,180,32,.6)
    silver='velvia' in key or 'provia' in key or 'ektachrome' in key
    cylinder(87,125,187,34,2.5 if silver else 1.18)
    cylinder(117,123,187,34,.63)
    cylinder(91,94,187,34,2)
    oval(87,187,34,[(0,14),(.73,18),(.78,55),(.81,18),(.92,8),(.95,100),(1,44)])
    cylinder(20,87,80,16,1.25)
    oval(20,80,16,[(0,4),(.76,5),(.82,45),(.91,99),(1,30)])
    # Project the flat sleeve onto the curved side, not a stretched rectangle.
    surface=np.asarray(label(key),dtype='float32')
    y=Y-125-33*z
    x=(np.arcsin(u)/np.pi+.5)*559
    inside=(abs(X-cx)<r)&(y>=0)&(y<480)
    texture=surface[y[inside].astype(int),x[inside].astype(int)]
    light=.35+.62*z-.18*u+.1*np.exp(-((u-.94)/.06)**2)
    light*=1-.31*np.exp(-np.maximum(y,0)/6)-.19*np.exp(-np.maximum(480-y,0)/4)
    gloss=20*np.exp(-((u+.49)/.21)**2)+9*np.exp(-((u+.68)/.05)**2)+6*np.exp(-((u-.82)/.08)**2)
    px[inside,:3]=texture*light[inside,None]+gloss[inside,None]
    px[inside,3]=255
    px[:,:,:3]+=noise[:,:,None]*2.1
    return Image.fromarray(np.clip(px,0,255).astype('uint8'))


if __name__=='__main__':
    OUT.mkdir(exist_ok=True)
    guide=(ROOT/'docs/film-guide/data.js').read_text()
    films=json.loads(guide.split('const films = ')[1].split(';')[0])
    for film in films:
        image=render(film['id'])
        image.thumbnail((410,485),Image.Resampling.LANCZOS)
        image.save(OUT/(film['id']+'.webp'),quality=94,method=6)
