"""Draws the SnoopTV icon: a retro TV with a record light. python3 Support/make_icon.py out.png"""
import sys
from PIL import Image, ImageDraw, ImageFilter
S = 2048
def grad(a, b):
    m = Image.linear_gradient("L").resize((S, S))
    return Image.composite(Image.new("RGB", (S, S), b), Image.new("RGB", (S, S), a), m)
def shape(f, blur=0):
    m = Image.new("L", (S, S), 0); f(ImageDraw.Draw(m))
    return m.filter(ImageFilter.GaussianBlur(blur)) if blur else m
def box(*v): return [int(x * S) for x in v]
img = grad((38, 44, 92), (13, 14, 34))
img = Image.composite(Image.new("RGB", (S, S), (6, 6, 18)), img, shape(lambda d: d.rounded_rectangle(box(.15, .33, .85, .82), int(.09 * S), fill=150), 50))
cream = Image.new("RGB", (S, S), (250, 244, 234))
def aerial(d):
    for x in (.33, .67): d.line(box(.5, .32, x, .15), fill=255, width=int(.026 * S)); d.ellipse(box(x - .025, .125, x + .025, .175), fill=255)
img = Image.composite(cream, img, shape(aerial))
img = Image.composite(cream, img, shape(lambda d: [d.rounded_rectangle(box(.15, .3, .85, .78), int(.09 * S), fill=255), d.rounded_rectangle(box(.27, .76, .35, .84), 30, fill=255), d.rounded_rectangle(box(.65, .76, .73, .84), 30, fill=255)]))
img = Image.composite(grad((52, 60, 120), (24, 26, 60)), img, shape(lambda d: d.rounded_rectangle(box(.2, .35, .8, .73), int(.055 * S), fill=255)))
img = Image.composite(Image.new("RGB", (S, S), (255, 70, 70)), img, shape(lambda d: d.ellipse(box(.37, .41, .63, .67), fill=110), 60))
img = Image.composite(grad((255, 120, 96), (236, 40, 66)), img, shape(lambda d: d.ellipse(box(.39, .43, .61, .65), fill=255)))
img.resize((1024, 1024), Image.LANCZOS).save(sys.argv[1])
