# Deploy on the Red Hat Demo Platform

This repository can be ordered through the **OpenShift Field Sourced Content (FSC)** catalog item. FSC deploys the application from `deploy/rhdp/` and a Showroom lab guide from the repository root. The layout follows [field-sourced-content-template PR #5](https://github.com/rhpds/field-sourced-content-template/pull/5).

> **Status:** verified on OpenShift 4.22.13 with an FSC-style Argo CD `Application` (Network only, mocks, a self-hosted model): install, second sync, and recovery from a forced kill during a Helm upgrade. **An RHDP order and Showroom are not yet verified.** See [Verification](#verification). Demo decisions can vary between runs with a small model.

RHDP supports cluster provisioning and some core workloads. The automation in this repository is the maintainers' responsibility.

## Order

| Setting | Value |
| --- | --- |
| Catalog item | **Dedicated Clusters**. The chart rejects Shared (multi-user) clusters. |
| Git repository URL | A public repository containing these files |
| Revision | A tag or full commit SHA for events; a branch while developing |
| Path | `deploy/rhdp` |
| Deploy Showroom? | Checked |
| Prerequisites | A default storage class and a MaaS language model. OpenShift AI and the Llama Stack operator are **not** required. |

Llama Stack runs as a plain `Deployment` (`llama-stack.managedByOperator=false`), so the installer does not touch any `DataScienceCluster`. The model endpoint must serve `/v1/models`: the chart waits for it before starting Llama Stack. The chart's wait step puts the model token in the pod spec and skips certificate verification. The whole installer Job, including retries, is limited to 90 minutes.

## What gets deployed

| Part | Behavior |
| --- | --- |
| Network workflow | Deployed |
| RAN workflow | Only when both predictor URLs are set |
| AAP and ServiceNow | Mocks. No playbook runs and tickets are held in memory. |
| Lightspeed, CPU demo, fast-path healer, LokiStack, log forwarding | Disabled |
| Dashboards | OpenShift login required |
| S4 and external Kafka Routes | Disabled. Both services stay reachable inside the cluster. |

Mocks are used because real AAP needs a licensed controller plus [manual project, template, and credential setup](integration-setup.md#aap-setup), and the `playbooks/ran-*.yml` files are placeholders with no tasks. See [the main README](../README.md#deploy) for real integrations.

## How it works

Argo CD renders `deploy/rhdp`, which creates the `adnr-installer` Job. The Job:

1. Downloads pinned, checksum-verified `oc` and `helm` clients.
2. Checks for a default storage class.
3. Clones the ordered repository and revision.
4. Clears any Helm release that an interrupted attempt left pending, by deleting only that revision's record.
5. Runs `make deploy` with a single cluster, mocks, and a Helm-installed edge chart.
6. Publishes the dashboard URLs in a `demo.redhat.com/userinfo` ConfigMap.

Running the Makefile keeps one source of truth for deployment settings. The trade-offs:

- FSC reports the order as provisioned before installation finishes. Argo CD health covers the Job, not the application resources it creates.
- The installer service account has `cluster-admin`. Use disposable, dedicated clusters only.
- Application images use the Makefile's `VERSION`, and that tag is rebuilt on every push to `main`. Pinning a Git revision does not pin the images. For events, set `app.imageVersion` (and `app.imageRegistry` if needed) to a tag that is never overwritten.
- The cluster needs outbound access to GitHub, the OpenShift mirror, `get.helm.sh`, the chart repository, container registries, and Hugging Face.
- Deleting the Argo CD Application does not uninstall the application. Retire the whole environment.

## Settings

FSC injects `deployer`, `gitops`, and, when the catalog item provisions a model key, `litemaas`. The chart maps `litemaas` to the `ADNR_LLM_*` settings and appends `/v1` to the URL if it is missing.

Other values are in [`deploy/rhdp/values.yaml`](../deploy/rhdp/values.yaml):

| Value | Use |
| --- | --- |
| `llm.url`, `llm.id`, `llm.token` | Model access when `litemaas` is not provided. Never commit a token. |
| `ran.detectUrl`, `ran.classifyUrl` | Enable RAN. Set both. |
| `ran.detectToken`, `ran.classifyToken` | Optional predictor tokens |
| `app.kafkaStorageClass` | Kafka storage class. Empty uses the cluster default. |
| `app.imageRegistry`, `app.imageVersion` | Override the application images |

The FSC role accepts extra Helm values, but we have not confirmed that the order form exposes them. If it does not, defaults can only be changed by committing to the ordered branch, which is unsuitable for tokens.

## Open questions for `#forum-demo-field-sourced-content`

1. Which OpenShift version do orders get? The quickstart documents 4.21+. A direct install worked on OpenShift 4.22.13.
2. How is MaaS access enabled, and does the provided model support what the Network agent needs?
3. Can an order pass extra Helm values (needed for RAN)?
4. Which Dedicated cluster size should we order? The quickstart documents 8+ vCPU and 32+ GB RAM for Network, with no combined RAN figure.
5. Do ordered clusters have a default storage class?
6. Does a content-only `ui-config.yml` with an empty `tabs` list render correctly?
7. Which user data reaches the guide? It does not depend on any: namespaces are fixed. It shows direct links when `openshift_console_url`, `network_dashboard_url`, or `ran_dashboard_url` are available.

## Lab guide

The guide is in `site.yml`, `ui-config.yml`, and `content/`. Build it before pushing, from the repository root:

```bash
podman run --rm -v "$PWD:/antora:z" -w /antora --entrypoint antora quay.io/rhpds/antora:v1.3.0 site.yml
```

`docker run` works too. Output goes to `www/`. AsciiDoc and `antora.yml` errors do not fail an order, so check the build output and the `antora-builder` container logs.

When changing the guide or deployment:

- The namespace names in `content/antora.yml` must match `app` in `deploy/rhdp/values.yaml`.
- The guide describes mocked automation. Update it if you enable real AAP or Lightspeed.
- Network dashboard screenshots come from other environments, some with real AAP.
- `content/modules/ROOT/images/incident-response.svg` is a copy of `docs/images/incident-response.svg`.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Order warns that Argo CD cannot deploy the repository | The warning includes the chart's message: no model configured, Shared cluster, or only one RAN URL. Also check the URL, revision, and path. |
| Dashboards never appear | `oc logs -n adnr-installer job/adnr-installer` |
| `No default storage class` | Mark a storage class as default, then sync again |
| Helm times out | Pod status and events in `hub`; a pending volume claim or insufficient capacity |
| Incidents have no diagnosis | `oc logs -n hub deployment/hub-agent-service`, and model access |
| No Showroom guide | Order details warning, then the `antora-builder` container logs |

## Verification

Record the revision and results for each live order:

- [ ] The order accepts the repository and path, and the `field-content` Application syncs.
- [ ] The `adnr-installer` Job completes, and a second sync also succeeds.
- [ ] Dashboard URLs appear in the order details.
- [ ] The Network dashboard requires login and loads.
- [ ] CrashLoop, OOM, and escalation incidents appear with the expected mock job or ticket references.
- [ ] If RAN is enabled: antenna failure, congestion, and normal-traffic exercises behave as the guide describes.
- [ ] The Showroom guide renders, including diagrams and images, and its steps match the environment.
