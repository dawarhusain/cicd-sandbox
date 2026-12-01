"""Every unit's per-env config files must have exactly the same keys, so a key added for dev can never be missing in prod."""
import json
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]


def key_paths(d, prefix=""):
    out = set()
    for k, v in d.items():
        p = f"{prefix}{k}"
        out.add(p)
        if isinstance(v, dict):
            out |= key_paths(v, p + ".")
    return out


def test_env_config_files_have_same_keys():
    checked = 0
    for y in sorted(ROOT.glob("jobs/*/job.yaml")):
        unit = yaml.safe_load(y.read_text())
        files = {e: c["config"] for e, c in (unit.get("envs") or {}).items() if "config" in c}
        if len(files) < 2:
            continue
        keys = {e: key_paths(json.loads((y.parent / f).read_text())) for e, f in files.items()}
        base_env, base = next(iter(keys.items()))
        for e, k in keys.items():
            assert k == base, f"{unit['name']}: {e} vs {base_env} differ: missing in {e}: {sorted(base - k)}, extra in {e}: {sorted(k - base)}"
        checked += 1
    assert checked > 0


def test_every_env_block_names_a_known_env():
    for y in list(ROOT.glob("jobs/*/job.yaml")) + list(ROOT.glob("lambdas/*/fn.yaml")):
        envs = (yaml.safe_load(y.read_text()).get("envs") or {}).keys()
        assert set(envs) <= {"dev", "prod"}, f"{y}: unknown env in {sorted(envs)}"
