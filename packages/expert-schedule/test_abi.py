"""Exercise the actual exported C symbol and check the Blood trap channel."""
import ctypes
import sys
from pathlib import Path


lib = ctypes.CDLL(str(Path(sys.argv[1]).resolve()))
passes = lib.br_expert_passes
passes.argtypes = [ctypes.c_int64] * 4
passes.restype = ctypes.c_int32
for tokens in range(1, 5):
    for history in (0, 1, 17, 128, 2**33):
        for misses in (-1, 0, 1, 4, 32, 2**32):
            result = passes(tokens, 8, history, misses)
            trap = lib.blood_last_trap_code()
            expected = 1 if history >= tokens and 0 <= misses * tokens <= history else 2
            if trap or result != expected:
                raise AssertionError((tokens, history, misses, result, expected, trap))
print("Expert schedule C ABI passed")
