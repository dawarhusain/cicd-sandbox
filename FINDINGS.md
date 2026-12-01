# CI/CD practice: findings (Glue + Lambda, GitHub Actions + CodePipeline)

Sandbox account 868054944287, region ap-south-1, repo `dawarhusain/cicd-sandbox`, PRs #1 to #10. Everything below was seen working in this sandbox unless marked **not verified**.

## 1. The flow that was built

```mermaid
flowchart LR
  PR[PR push] --> T[GitHub Actions: pytest, compile, build wheels]
  T --> PL[terraform plan dev + prod, read-only role via OIDC, summary comment on PR]
  PL --> M[merge to main, blocked unless checks pass]
  M --> S[CodePipeline V2: Source]
  S --> D[ApplyDev: CodeBuild, role apply-dev]
  D --> PP[PlanProd: CodeBuild, read-only role, saved plan + PLAN_SUMMARY]
  PP --> A[Approve: message shows prod plan summary]
  A --> P[ApplyProd: CodeBuild, role apply-prod, applies exactly the saved plan]
```

- PR side never holds write access. It assumes `cicd-sandbox-gh-plan` (ReadOnlyAccess) through GitHub OIDC; no AWS keys stored in GitHub. Plan runs with `-lock=false` so it never writes the lock file.
- Deploy side: three CodeBuild projects, three roles. `apply-dev` can only touch dev, `apply-prod` only prod, `plan-prod` is read-only.
- Units are folders: `jobs/<name>/job.yaml`, `lambdas/<name>/fn.yaml`, discovered with `fileset` + `yamldecode`. Adding a job is adding a folder.

## 2. Handover exercises

| # | Exercise | Result |
|---|---|---|
| 1 | Change only the Glue script | Plan shows a new S3 object (content-hashed key) and the job's `script_location` change, in dev and prod. Lambda untouched. |
| 2 | Change only the Lambda code | Plan shows `source_code_hash` change, new version, alias `live` moving. Glue untouched. No false diffs. |
| 3 | Failing test | `test` check failed, PR #6 showed `BLOCKED`, could not merge. |
| 4 | Merge | Dev applied by itself, pipeline waited at Approve, prod applied only after Approve. |
| 5 | Console drift on trigger schedule | Changed dev trigger to `cron(01 04 * * ? *)` in console; next plan showed it reverting to `cron(0 4 * * ? *)`, and the next apply put it back. |
| 6 | Teardown | Pending (user deferred). `scripts/cleanup.sh` is ready. |

All change-detection rounds done: PRs #7, #8 (Glue), #9 (Spark + connection), #11 (Lambda env, layer, schedule, connection attach), #12 (change all of those, remove a unit).

## 3. Change detection: what shows up in a plan

All verified with real plans (PRs #7 and #8) and applied through the pipeline.

| What changed | How it is wired | What the plan shows |
|---|---|---|
| Glue script | S3 key `glue/<job>/<md5>/main.py`, `source_hash` | new object + `script_location` change |
| Lambda code | `source_code_hash` from a hash of the `.py` files, `publish = true` | hash change, new version, alias move |
| Job argument (env var style) | `arguments:` map in job.yaml becomes `--KEY` in `default_arguments` | `"--LOG_LEVEL" = "INFO" -> "DEBUG"` |
| Config file in S3 | key `glue/<job>/config/<md5>/config.json`, passed as `--config_path` | object replaced, `--config_path` changes |
| Wheel (python shell) | key `glue/<job>/lib/<source hash>/<wheel>`, passed as `--extra-py-files` | object replaced, `--extra-py-files` changes |
| Wheel (Spark) | same, passed as `--additional-python-modules` | created correctly (PR #9) |
| Trigger cron | `schedule:` in job.yaml | `schedule` change |
| Trigger enable/disable | `trigger_enabled:` in job.yaml | `enabled = false -> true` |
| Spark settings | `glue_version`, `worker_type`, `number_of_workers` are plain attributes | plain attribute diff |
| Glue connection | `connections:` list in job.yaml, attached by name | list diff; attach (PR #11) and detach (PR #12) both applied |
| Lambda env vars | `env_vars:` map in fn.yaml | `"LOG_LEVEL" = "INFO" -> "DEBUG"`, new version, alias move |
| Lambda memory / timeout | `memory:` / `timeout:` in fn.yaml | plain attribute diff, new version, alias move |
| Lambda layer | `layers:` in fn.yaml; one layer per lib, zip layout `python/<pkg>`, keyed on lib source hash | layer version replaced, function `layers` changes; old version deleted |
| Lambda schedule | EventBridge rule + target on the `live` alias + invoke permission; `schedule:` / `schedule_enabled:` in fn.yaml | `state = "DISABLED" -> "ENABLED"` |
| Removing a unit | delete the `jobs/<name>/` folder | every resource of that unit destroyed (7 for a Glue job), nothing else touched |

Findings:

- **Hash the wheel's source, not the wheel file.** A rebuilt wheel can differ byte for byte (timestamps, build tool versions), so hashing the `.whl` would show a fake change on every build. The key is an md5 of `pyproject.toml` + `src/**/*.py`. Unchanged lib gave no diff across GitHub runners and CodeBuild.
- **The wheel must be built everywhere Terraform runs**: PR plan, ApplyDev, PlanProd, ApplyProd. One script, `scripts/build_wheels.sh`, called from `pr.yml` and both buildspecs. Build backend is pinned (`setuptools==75.3.0`).
- **Lambda layer import verified at runtime**: invoking `prod_practice_fn:live` returned `[lambda] dt_common v3` after the lib change, so one lib change moved both the Glue wheel and the Lambda layer in one PR.
- **The schedule targets the `live` alias**, so a deploy moves the schedule to the new version with no extra change.
- **Wheel import verified at runtime** for python shell: a manual run of `prod_practice_job` printed `[glue] dt_common v2`. Spark job was never run, so `--additional-python-modules` from S3 at runtime is **not verified**.
- **`create_before_destroy` on content-hashed S3 objects.** Without it Terraform deletes the old file first, so a job running during the deploy could lose its script, config or wheel. Added in PR #8.
- **Pin versions in `--additional-python-modules`.** An unpinned `pandas` installs whatever is latest at run time; the plan never shows that change. This is a rule, not something Terraform can catch.
- **Display noise:** replaced S3 objects show `- tags = {} -> null`. Harmless.
- **Drift is only noticed when a plan runs.** Nothing schedules a drift check, and the next deploy silently reverts console changes. **Not built:** a scheduled plan that alerts on drift.
- **Not verified:** whether `source_hash` notices someone overwriting the S3 object outside Terraform (it compares the local hash with state, probably not the remote file).

## 4. Prod gets exactly what was approved

- **A PR's plan comment goes stale.** PR #12's prod comment said `5 to add, 3 to change, 8 to destroy` because it ran before PR #11 reached prod; at approval PlanProd showed the real `2 to add, 4 to change, 9 to destroy`. Trust the number at Approve, not the PR comment. (Fix if needed: require branches up to date before merge, which re-runs checks.)

- PlanProd runs `terraform plan -out=tfplan`, exports `PLAN_SUMMARY` (the `Plan:` line), and saves `tfplan` plus `.build/` (Lambda zip) as an artifact.
- The approval message uses `#{PlanProd.PLAN_SUMMARY}`. Verified it renders, for example `Prod plan: Plan: 2 to add, 2 to change, 2 to destroy.`
- ApplyProd applies that saved file, not a fresh plan. So prod cannot pick up anything that changed after you approved.
- **Not verified:** that Terraform refuses the saved plan if prod state changed between PlanProd and ApplyProd (it should, "stale plan").
- Updating the pipeline with Terraform did not start a run by itself; the first run of the new shape came from the next merge.

## 5. Tag wall (containment so the pipeline cannot touch other teams)

Design (in `infra/bootstrap/main.tf`):

- Every env resource gets `team=data-team`, `env=<dev|prod>`, `project=cicd-sandbox` via provider `default_tags`.
- Change/delete Glue jobs and triggers, Lambda functions and aliases: only if `aws:ResourceTag/team = data-team` AND `aws:ResourceTag/env` = the role's env.
- Create: only if the request carries those tags (`aws:RequestTag`).
- Things that cannot carry tags are scoped another way: IAM roles and policies by name prefix (`dev_*`, `prod_*`), log groups by name, S3 by bucket name, Lambda alias by its function.
- `iam:AttachRolePolicy` only for the two AWS service policies; `iam:PassRole` only to glue and lambda.
- Reads stay broad (`ReadOnlyAccess`), because Terraform refreshes everything and many list calls cannot be scoped.

How it was tested: real calls as the real role, by starting the `cicd-sandbox-apply-dev` CodeBuild project with a buildspec override (`--source-type-override NO_SOURCE --artifacts-override type=NO_ARTIFACTS`, both needed because the project normally takes pipeline artifacts).

| Probe as apply-dev | Result |
|---|---|
| Tag another team's untagged Glue job with our tags | **Allowed before fix (hole)**, denied after fix |
| Delete that job | **Deleted before fix**, denied after fix |
| Stop the prod trigger | Denied |
| Tag the prod Lambda | Denied |
| Delete another team's Glue connection | Denied |
| Tag our own dev job | Allowed |
| Create Glue job / Lambda with our tags | Allowed (after fix too) |

**The hole (fixed in PR #10):** `glue:TagResource` and `lambda:TagResource` were also listed in the "create with our tags" statements, which only check `aws:RequestTag`. So the role could stamp `team=data-team, env=dev` onto any untagged resource, after which the "change only our tagged" statement let it update or delete it. Fix: `TagResource` only on resources that already carry our tags. Verified that tagging at create time does not need `TagResource` for Glue jobs or Lambda, so creates still work.

Other findings:

- **A PR that needs new rights for the apply role must have its bootstrap change applied before merge.** PR #11 was merged first: Dev failed with AccessDenied on `lambda:PublishLayerVersion` and `events:PutRule`, after the Glue part had already applied (partial apply). Fix: apply bootstrap, then `aws codepipeline retry-stage-execution --retry-mode FAILED_ACTIONS`. Prod was never touched because Dev stops the run.
- **Lambda layers and EventBridge rules are scoped by name** (`dev_*`, `prod_*`), like IAM roles. Invoke permission (`lambda:AddPermission`) is scoped to our tagged functions.

- **Attaching another team's connection by name needs no connection permissions.** Our Spark job attached the untagged `other_team_network` with zero `glue:*Connection` actions in the role.
- **Name-prefix scoping is weaker than tags.** Another team's IAM role named `dev_something` is reachable by apply-dev. At work, existing jobs and roles cannot be renamed, so tags are the real wall; prefixes only help for new resources.
- **ReadOnlyAccess on the apply and plan roles can read other teams' configs**, including Lambda environment variables. Keep secrets out of env vars (use Secrets Manager or SSM).
- **Not verified:** that every Glue and Lambda action Terraform might call (concurrency, event invoke config, job run control, and so on) honours the tag conditions. Only the actions listed above were probed.

## 6. GitHub OIDC

- GitHub now sends the immutable-id form of `sub`: `repo:dawarhusain@45353943/cicd-sandbox@1478348574:pull_request`. A trust policy with only `repo:dawarhusain/cicd-sandbox:pull_request` fails with AssumeRoleWithWebIdentity AccessDenied. Found via CloudTrail.
- The trust currently accepts both forms. The name form keeps the name-squatting risk (someone re-registers the name after a rename or delete); dropping it is pending.
- Fork PRs to a public repo get no `id-token`, so they cannot assume the plan role.
- Full flow and Q&A: `OIDC_FLOW.md`.

## 7. Smaller gotchas

- A fine-grained GitHub token with Actions read only cannot `gh run rerun`; push a commit to re-trigger checks.
- Two jobs both with `main.py` collide in pytest (`import main` is cached once). Give scripts distinct names (`spark_main.py`).
- Glue job runs create log groups `/aws-glue/python-jobs/*` that Terraform does not own; teardown must delete them (now in `cleanup.sh`).
- Python shell uses `python_version = "3.9"` with fractional `max_capacity = 0.0625`; Spark uses Glue 5.0, `python_version = "3"`, `worker_type` + `number_of_workers`, and no `max_capacity`.
- An inline CodeBuild buildspec line with `: ` inside a quoted string breaks YAML parsing; use a `|` block.
- Branch protection with `enforce_admins` is what makes "blocked" apply to the repo owner too.

## 8. Not verified (consolidated)

- Spark job runtime: `--additional-python-modules` from S3, connection networking.
- `source_hash` detecting an S3 object overwritten outside Terraform.
- Stale saved plan refused at ApplyProd.
- Tag conditions honoured by every Glue/Lambda action Terraform might call.

## 9. Still to do

- Teardown (exercise 6): `scripts/cleanup.sh`, then delete the GitHub token and `gh auth logout`, uninstall the AWS Connector GitHub app, remove the `practice-admin` IAM user, close the sandbox account.
- Optional: drop the name-form OIDC `sub`; move actions off Node 20; AI plan explanation on PRs; scheduled drift check.
