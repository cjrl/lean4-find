"""Press keys on the X display in $DISPLAY: type.py KEYS...

A text is typed; <C-g>, <M-l> or <Return> is one key.
"""
import ctypes, sys, time
X=ctypes.CDLL("libX11.so.6"); T=ctypes.CDLL("libXtst.so.6")
X.XOpenDisplay.restype=ctypes.c_void_p; X.XKeysymToKeycode.argtypes=[ctypes.c_void_p,ctypes.c_ulong]; X.XStringToKeysym.restype=ctypes.c_ulong
X.XKeycodeToKeysym.restype=ctypes.c_ulong; X.XKeycodeToKeysym.argtypes=[ctypes.c_void_p,ctypes.c_ubyte,ctypes.c_int]
T.XTestFakeKeyEvent.argtypes=[ctypes.c_void_p,ctypes.c_uint,ctypes.c_int,ctypes.c_ulong]; X.XFlush.argtypes=[ctypes.c_void_p]
d=X.XOpenDisplay(None)
X.XDefaultRootWindow.restype=ctypes.c_ulong; X.XDefaultRootWindow.argtypes=[ctypes.c_void_p]
X.XWarpPointer.argtypes=[ctypes.c_void_p,ctypes.c_ulong,ctypes.c_ulong]+[ctypes.c_int]*6
X.XSetInputFocus.argtypes=[ctypes.c_void_p,ctypes.c_ulong,ctypes.c_int,ctypes.c_ulong]
X.XWarpPointer(d,0,X.XDefaultRootWindow(d),0,0,0,0,8,8); X.XSetInputFocus(d,1,1,0); X.XFlush(d); time.sleep(.2)
def code(n): return X.XKeysymToKeycode(d,X.XStringToKeysym(n.encode()))
def press(n,mods=()):
    ks=X.XStringToKeysym(n.encode()); c=X.XKeysymToKeycode(d,ks)
    if X.XKeycodeToKeysym(d,c,0)!=ks: mods=tuple(mods)+("Shift_L",)
    for m in mods: T.XTestFakeKeyEvent(d,code(m),1,0)
    T.XTestFakeKeyEvent(d,c,1,0); T.XTestFakeKeyEvent(d,c,0,0)
    for m in mods: T.XTestFakeKeyEvent(d,code(m),0,0)
    X.XFlush(d); time.sleep(0.12)
names={" ":"space","_":"underscore",".":"period","*":"asterisk","=":"equal",",":"comma"}
for a in sys.argv[1:]:
    if a.startswith("<"):
        p=a.strip("<>").split("-"); press(p[-1],[{"M":"Alt_L","C":"Control_L","S":"Shift_L"}[m] for m in p[:-1]])
    else:
        for ch in a: press(names.get(ch,ch))
