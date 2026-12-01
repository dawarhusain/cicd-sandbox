"""A lib's current source must match the released wheel of its current version, so changing lib code without bumping the version fails the PR."""
import re
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def test_source_matches_release_of_current_version():
    for lib in sorted(p for p in (ROOT / "libs").iterdir() if (p / "releases").is_dir()):
        version = re.search(r'version\s*=\s*"([^"]+)"', (lib / "pyproject.toml").read_text()).group(1)
        wheel = lib / "releases" / f"{lib.name}-{version}-py3-none-any.whl"
        assert wheel.exists(), f"{lib.name} {version}: no release wheel. Bump done? Run scripts/build_wheels.sh and copy dist/*.whl into releases/"
        src = {str(p.relative_to(lib / "src")): p.read_text() for p in (lib / "src").rglob("*.py")}
        with zipfile.ZipFile(wheel) as z:
            rel = {n: z.read(n).decode() for n in z.namelist() if n.endswith(".py")}
        assert src == rel, f"{lib.name}: source differs from released {version}. Changed lib code? Bump the version and cut a new release."
