#!/usr/bin/env python3
"""Real mouse taps on the test's X display (no third-party package).

  x(tap.py) single|double X Y
"""
import ctypes as ct
import os
import sys
import time
from ctypes import c_char_p, c_int, c_uint, c_ulong, c_void_p

lib = ct.CDLL("libX11.so.6")
tst = ct.CDLL("libXtst.so.6")
lib.XOpenDisplay.argtypes = [c_char_p]
lib.XOpenDisplay.restype = c_void_p
lib.XFlush.argtypes = [c_void_p]
lib.XCloseDisplay.argtypes = [c_void_p]
tst.XTestFakeMotionEvent.argtypes = [c_void_p, c_int, c_int, c_int, c_ulong]
tst.XTestFakeButtonEvent.argtypes = [c_void_p, c_uint, c_int, c_ulong]

display = lib.XOpenDisplay(None)
if not display:
    sys.exit("no display")
kind, x, y = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
tst.XTestFakeMotionEvent(display, -1, x, y, 0)
lib.XFlush(display)
time.sleep(0.05)
for _ in range(2 if kind == "double" else 1):
    tst.XTestFakeButtonEvent(display, 1, 1, 0)
    lib.XFlush(display)
    time.sleep(0.045)
    tst.XTestFakeButtonEvent(display, 1, 0, 0)
    lib.XFlush(display)
    time.sleep(0.08)
lib.XCloseDisplay(display)
