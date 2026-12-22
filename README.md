# SUSE SLES 16 on Cisco Unified Edge

This directory contains an example automation set for preparing Cisco Intersight, deploying Cisco Unified Edge and server profiles, and starting the SLES 16 operating system installation workflow.

The scripts use the variables in `intersight_deploy_validate_vars.txt`. The YAML files provide the per-server cloud-init configuration uploaded to Intersight during OS installation. Review and adapt all environment-specific values before using this directory in another organization or on another network.

## Contents

| File | Purpose |
| --- | --- |
| `intersight_deploy_validate_vars.txt` | Main configuration for organization, profile naming, policies, network, boot, deployment, and OS installation. |
| `intersight_deploy_validate.sh` | Creates or reconciles configured Intersight objects, deploys and activates the selected profiles, then validates the result. |
| `intersight_os_install.sh` | Checks OS installation prerequisites, uploads the local cloud-init files as Intersight OS Configuration Files, resolves or creates the OS image object, starts install jobs, and monitors their workflows. |
| `intersight_policy_reconcile.sh` | Compares supported existing policies with the desired vars-file settings and asks before provisioning detected changes. |
| `intersight_cleanup_strict.sh` | Removes selected server-profile or Unified Edge resources scoped to the configured organization. Cleanup is destructive. |
| `sles16-server1.yaml` … `sles16-server5.yaml` | Per-node SLES 16 cloud-init configuration files. File index 1–5 matches profile index 1–5. |
| `API-Keys.txt`, `T3-SecretKey.txt` | Local Intersight API credentials. Keep these private; do not put their contents in documentation, logs, screenshots, or source control. |

## Requirements

- macOS or Linux with Bash.
- Cisco `isctl` CLI available on `PATH` and configured for the intended Intersight tenant.
- `jq` available on `PATH`.
- Access to the target Intersight organization and the permissions required for the selected operations.
- Valid API key ID and corresponding secret key file.
- A reviewed variables file and valid SLES 16 cloud-init YAML files for every configured server profile.
- For an OS installation, a reachable SLES installation image URL and valid OS vendor/version and installation settings in the vars file.

## Configure before running

1. Review `intersight_deploy_validate_vars.txt`. Confirm `ORG_NAME`, `RESOURCE_GROUP_NAME`, `PREFIX`, profile count and naming, network values, policy values, and OS installation settings match the intended environment.
2. Keep the API key ID in the API-key lookup file and the matching private key in the secret-key file. The API lookup format is one entry per line: `<name> <intersight-api-key-id>`. The scripts select the entry using `API_KEY_NAME` when set, otherwise the prefix without its trailing dash.
3. Check `SECRET_KEY_PATH` in the vars file points to the correct local private key file. Do not paste private key content into the vars file.
4. Review all five `sles16-server*.yaml` files. Replace any example or placeholder registration, password, SSH-key, hostname, and other site-specific values before use. Protect these files because cloud-init may contain credentials or other sensitive configuration.
5. Confirm each YAML filename matches `OS_CONFIG_FILE_PREFIX`, `OS_CONFIG_FILE_SUFFIX`, and `SERVER_PROFILE_COUNT`. `OS_CONFIG_DIR` is resolved relative to this script directory when it is relative.
6. Confirm the node addresses are unique and approved for the target network. The current example assigns the management IPv4 address, gateway, and DNS to `bond0`; VLAN 1321 carries a separate IPv4 address. IPv6 is disabled in these configured connections. Confirm physical interface names and VLAN IDs match the hardware and switching configuration.

## Recommended workflow

Run the commands from this directory. The scripts default to the local vars file and credentials, but explicit paths make the selected inputs clear.

### 1. Review script options

```bash
./intersight_deploy_validate.sh --help
./intersight_os_install.sh --help
./intersight_cleanup_strict.sh --help
```

### 2. Deploy and validate Intersight profiles

```bash
./intersight_deploy_validate.sh \
  --vars ./intersight_deploy_validate_vars.txt \
  --api-key-file ./API-Keys.txt \
  --api-key-name t3 \
  --secret-key ./T3-SecretKey.txt
```

The deploy script can target `server-profiles`, `unified-edge`, or `both` with `--deploy-scope`. Server-profile runs create or reconcile required policies and profiles, deploy and activate the profiles, and validate their state. When `ENABLE_OS_INSTALL=true`, it checks whether the expected local YAML files exist and prints the OS install command as the next step. This final message does not start OS installation.

### 3. Check OS installation prerequisites

```bash
./intersight_os_install.sh \
  --validate-only \
  --vars ./intersight_deploy_validate_vars.txt \
  --api-key-file ./API-Keys.txt \
  --api-key-name t3 \
  --secret-key ./T3-SecretKey.txt
```

Validation checks the organization, target profiles, OS configuration objects, image/catalog and HCL-related prerequisites, OSDU, and boot policy. It does not create OS install jobs.

### 4. Prepare OS installation objects (optional)

```bash
./intersight_os_install.sh \
  --prepare-only \
  --vars ./intersight_deploy_validate_vars.txt \
  --api-key-file ./API-Keys.txt \
  --api-key-name t3 \
  --secret-key ./T3-SecretKey.txt
```

Preparation uploads the cloud-init files as Intersight OS Configuration Files and resolves or creates the configured OS image object. It does not start install jobs.

### 5. Start and monitor the OS installation workflow

```bash
./intersight_os_install.sh \
  --vars ./intersight_deploy_validate_vars.txt \
  --api-key-file ./API-Keys.txt \
  --api-key-name t3 \
  --secret-key ./T3-SecretKey.txt
```

This full run starts Intersight OS install jobs for the configured profiles and monitors their workflow status. It can cancel an existing active OS-install workflow for a target server before retrying. Confirm the target profile list, OS image URL, OS vendor/version, cloud-init files, boot policy, and server selection before running.

## Supporting operations

### Reconcile policy settings

```bash
./intersight_policy_reconcile.sh \
  ./intersight_deploy_validate_vars.txt \
  ./T3-SecretKey.txt
```

This script reports differences for supported policies and prompts before provisioning changes. Review the proposed changes and target organization before answering yes.

### Cleanup

```bash
./intersight_cleanup_strict.sh --help
```

Cleanup supports `server-profiles`, `unified-edge`, or `both`. It can unassign and delete resources. Run only after confirming the organization and cleanup scope in the vars file; do not treat cleanup as a validation command.

## Optional OS install components

Each `sles16-server*.yaml` embeds a `provisioning.env` file and scripts that read its `INSTALL_*` switches. Use `true` or `false` for these switches; the NVIDIA script also accepts `force`. A switch set to `true` enables that component’s host-preparation path; `false` skips that component. `INSTALL_NVIDIA=force` also runs its setup path. Review the component-specific settings and network effects below before changing a switch.

| Switch | When `true` | Current value in all five files |
| --- | --- | --- |
| `INSTALL_RKE2` | Runs the RKE2 host-preparation/install path. `RKE2_TYPE` selects `server` or `agent`; agent mode requires both `RKE2_SERVER_URL` and `RKE2_TOKEN`. `START_RKE2_NOW` controls whether the service is started immediately. | `false` |
| `INSTALL_NVIDIA` | Adds the configured NVIDIA/CUDA repositories and installs NVIDIA driver packages; GPU support and repository access are required. CUDA toolkit installation is separately controlled by `INSTALL_CUDA_TOOLKIT`, which is currently `false`. | `true` |
| `INSTALL_KVM` | Installs and configures KVM/libvirt, including its services, default storage pool, and virtual network. Its first-boot finalizer also applies `KVM_ENABLE_COCKPIT` and `KVM_OPEN_COCKPIT_FIREWALL`. | `true` |
| `INSTALL_PODMAN` | Installs and configures Podman, including configured rootless access and system/user sockets. Its first-boot finalizer applies `PODMAN_ENABLE_COCKPIT` and `PODMAN_OPEN_COCKPIT_FIREWALL`. | `true` |

In the current files, the KVM and Podman Cockpit switches and their firewall switches are `true`. Their enabled setup scripts start `cockpit.socket` and add the Cockpit service or TCP port 9090 to the default firewalld zone when firewalld is active. Review the server’s management-network reachability and firewall policy before using this setting. The RKE2 install path stops and disables `firewalld`; enabling RKE2 therefore changes host firewall behavior and should be planned with the required cluster networking.

The embedded scripts are part of the OS configuration file; there is no separate per-node install script to run for these four switches. They are applied as part of OS installation and, for KVM and Podman, through first-boot finalizers. These switches control software and host setup inside SLES; they are separate from the Intersight profile deployment and OS-install workflow controls described above.

## Configuration notes

- `SERVER_PROFILE_COUNT` controls the number of profile names and per-node YAML files expected by the OS workflow.
- Profile names are generated from `PROFILE_NAME_PREFIX` and `PROFILE_NAME_PAD_WIDTH`.
- `ENABLE_OS_INSTALL=true` in the deploy vars file only enables local OS-config presence checking and prints the follow-up command. Start the OS workflow by running `intersight_os_install.sh` without `--validate-only` or `--prepare-only`.
- `OS_IMAGE_VENDOR` must be defined in the vars file. Keep the vendor spelling aligned with the value accepted by the selected Intersight OS image/HCL configuration.
- `OS_IMAGE_LINK` and `VMEDIA_FILE_LOCATION` must refer to the intended installation media and be reachable by the server’s virtual-media workflow.
- Do not store private keys, API key IDs, cleartext passwords, or other sensitive values in a README or commit them to a shared repository.

## Troubleshooting

- **Missing command:** install or expose `isctl` and `jq` on `PATH`.
- **API authentication or connectivity failure:** verify the API key lookup entry, secret-key file path and permissions, tenant access, and Intersight connectivity. Do not print private-key contents while debugging.
- **Missing local OS configuration file:** verify `SERVER_PROFILE_COUNT`, `OS_CONFIG_DIR`, `OS_CONFIG_FILE_PREFIX`, and `OS_CONFIG_FILE_SUFFIX`; confirm the matching `sles16-serverN.yaml` files are present.
- **Invalid OS vendor/version:** set `OS_IMAGE_VENDOR` and OS HCL version values in the vars file to values recognized by the target Intersight catalog. Check the image object and software repository catalog configuration.
- **OS installation does not start:** use `--validate-only` to review prerequisite failures, then verify every configured profile, OS config file, OS image, HCL version, OSDU, and boot policy. The deployment script’s “Next step” message is a handoff, not an install trigger.
- **Workflow failure:** inspect the Intersight Requests/workflow status and the script’s reported failure reason; correct the underlying image, boot, network, or cloud-init issue before retrying.

## Security and source-control handling

Credential and deployment files in this directory are local environment material. Keep private-key files out of source control, restrict their filesystem permissions, and avoid committing vars or cloud-init files that contain passwords or tenant-specific sensitive data. Use a sanitized example vars file and placeholder-only cloud-init files when sharing this folder. Before publishing, inspect the Git staging area and repository history for accidental credential exposure; removing a file from the latest commit does not remove it from earlier history.
