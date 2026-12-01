"""Print a markdown table summarizing a Terraform plan JSON (terraform show -json plan.out)."""
import json
import sys

SYMBOL = {
    ("create",): "+ create",
    ("delete",): "- destroy",
    ("update",): "~ update",
    ("delete", "create"): "-/+ replace",
    ("create", "delete"): "+/- replace",
}


def changed_attrs(before, after):
    before = before or {}
    after = after or {}
    keys = sorted(set(before) | set(after))
    return [k for k in keys if before.get(k) != after.get(k)]


def summarize(plan):
    rows = []
    for rc in plan.get("resource_changes", []):
        actions = tuple(rc["change"]["actions"])
        if actions in (("no-op",), ("read",)):
            continue
        attrs = changed_attrs(rc["change"].get("before"), rc["change"].get("after"))
        unknown = sorted((rc["change"].get("after_unknown") or {}).keys())
        if actions == ("update",):
            shown = [a for a in attrs if a not in unknown] or attrs
        else:
            shown = []
        forced = [p[0] for p in rc["change"].get("replace_paths", []) if p]
        rows.append((SYMBOL.get(actions, "/".join(actions)), rc["address"], ", ".join(shown), ", ".join(forced)))
    return rows


def main(path):
    with open(path) as f:
        plan = json.load(f)
    rows = summarize(plan)
    if not rows:
        print("**No changes.**")
        return
    print("| action | resource | changed | forces replace |")
    print("|---|---|---|---|")
    for action, addr, attrs, forced in rows:
        print(f"| `{action}` | `{addr}` | {attrs} | {forced} |")


if __name__ == "__main__":
    main(sys.argv[1])
