#!/usr/bin/env python3
"""Inject apply-patches call into debian/rules unpack-stamp target."""
import sys, re

rules_path = sys.argv[1] if len(sys.argv) > 1 else "debian/rules"
patches_dir = sys.argv[2] if len(sys.argv) > 2 else "/build/src/debian/patches"

with open(rules_path) as f:
    content = f.read()

old = "\t#QUILT_PATCHES=debian/patches QUILT_SERIES=series-postunpack quilt --quiltrc /dev/null push -a || test $$? = 2"
new = f"\tapply-patches {patches_dir} NVIDIA-Linux/kernel"

if old not in content:
    sys.exit(f"ERROR: expected quilt comment not found in {rules_path}")

content = content.replace(old, new)
print(f"Patched {rules_path}: quilt comment → apply-patches call")

# execstack was removed from Ubuntu 26.04.  Replace every invocation with a
# no-op so the target succeeds silently.  Modern GCC marks stacks as
# non-executable by default, so this is safe.
content = re.sub(r'find\s+[^\n]+\|\s*xargs\s+[^\n]*\bexecstack\b[^\n]*', 'true', content)
content = re.sub(r'\bexecstack\b[^\n]*', 'true', content)

with open(rules_path, "w") as f:
    f.write(content)
print(f"Patched {rules_path}: stubbed out execstack calls")
