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

borrow = lib.br_borrow_layers
borrow.argtypes = [ctypes.c_int32] * 6
borrow.restype = ctypes.c_int32
for experts in (8, 64, 256):
    for original in range(1, 16):
        for slots in (1, experts, experts + 1, original * experts):
            for target in range(1, experts + 1):
                resident = (40 - original) * (experts // 2)
                result = borrow(40, experts, resident, slots, original, target)
                trap = lib.blood_last_trap_code()
                # Independent search for the smallest legal borrowed group.
                expected = next((n for n in range(1, original + 1)
                                 if n * experts >= slots and (40 - n) * target <= resident), original)
                if slots > original * experts:
                    expected = 0
                if trap or result != expected:
                    raise AssertionError((experts, original, slots, target, result, expected, trap))
print("Expert placement C ABI passed")

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "apps/bloodrunner/scripts"))
from expert_replay import rank, MODES

scores = [7, 10, 10, 9] + [0] * 252 + [1, 2, 4, 3] + [0] * 252
for mode, fraction in MODES.items():
    plan = rank(lib, scores, 4, mode)
    preferred = [i for i, mark in enumerate(plan) if mark == 2]
    expected = [1, 2, 258, 259] if not fraction else sorted([1, 2, 3, 0][:fraction * 4 // 100])
    if preferred != expected:
        raise AssertionError((mode, preferred, expected))
print("Blood frequency ranking ABI passed")
