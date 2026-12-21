#!/usr/bin/env bash
set -euo pipefail

# -----------------------------------------------------------------------------
# Intersight OS Install Workflow Script (Strict Org Scope)
#
# Purpose:
# - Use configured cloud-init YAML files as Intersight OS Configuration Files
# - Initiate built-in "Install Operating System" workflow for configured servers
# - Use an existing SuSE/SLES OS image link if present; otherwise create one using
#   the same URL as vMedia policy target (VMEDIA_FILE_LOCATION)
# - Monitor installation via workflow state (same backend shown in Requests view)
#
# Strictness:
# - All mutable actions are scoped to Organization.Moid == target org
# - No cross-organization updates
# -----------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

show_help() {
  cat <<EOF
Usage:
  $(basename "$0") [OPTIONS] [VARS_FILE] [SECRET_KEY_FILE]
  $(basename "$0") --help

Purpose:
  Upload cloud-init YAML files as Intersight OS Configuration Files, ensure the
  OS image object exists, start OS install jobs, and monitor the install
  workflows for the configured server profiles.

Defaults:
  VARS_FILE        ./intersight_deploy_validate_vars.txt
  API key file     ./API-Key.txt, or ./API-Keys.txt
  Secret key file  ./\${PREFIX%-}-SecretKey.txt

Credential file format:
  API-Key.txt or API-Keys.txt must contain one entry per line:

    <prefix-without-trailing-dash> <intersight-api-key-id>

  Blank lines and lines beginning with '#' are ignored. The credential name is
  taken from API_KEY_NAME if set, otherwise from PREFIX in the variables file
  with the trailing dash removed.

Overrides:
  --validate-only
  --prepare-only
  --vars FILE
  --secret-key FILE
  --api-key-file FILE
  --api-key-name NAME
  API_KEY_FILE=./API-Key.txt
  API_KEY_NAME=\${PREFIX%-}

Examples:
  ./intersight_os_install.sh
  ./intersight_os_install.sh --validate-only
  ./intersight_os_install.sh --prepare-only
  ./intersight_os_install.sh --vars ./intersight_deploy_validate_vars.txt
  ./intersight_os_install.sh --api-key-file ./API-Keys.txt --api-key-name \${PREFIX%-}
EOF
}

usage_error() {
  printf 'ERROR: %s\n\n' "$1" >&2
  show_help >&2
  exit 2
}

VARS_FILE=""
SECRET_KEY_OVERRIDE=""
API_KEY_FILE_OVERRIDE=""
API_KEY_NAME_OVERRIDE=""
VALIDATE_ONLY=false
PREPARE_ONLY=false
POSITIONAL_ARGS=()

while (( $# > 0 )); do
  case "$1" in
    -h|--help|help)
      show_help
      exit 0
      ;;
    --validate-only|--check)
      VALIDATE_ONLY=true
      shift
      ;;
    --prepare-only)
      PREPARE_ONLY=true
      shift
      ;;
    --vars)
      [[ $# -ge 2 ]] || usage_error "--vars requires a file path"
      VARS_FILE="$2"
      shift 2
      ;;
    --vars=*)
      VARS_FILE="${1#--vars=}"
      shift
      ;;
    --secret-key)
      [[ $# -ge 2 ]] || usage_error "--secret-key requires a file path"
      SECRET_KEY_OVERRIDE="$2"
      shift 2
      ;;
    --secret-key=*)
      SECRET_KEY_OVERRIDE="${1#--secret-key=}"
      shift
      ;;
    --api-key-file)
      [[ $# -ge 2 ]] || usage_error "--api-key-file requires a file path"
      API_KEY_FILE_OVERRIDE="$2"
      shift 2
      ;;
    --api-key-file=*)
      API_KEY_FILE_OVERRIDE="${1#--api-key-file=}"
      shift
      ;;
    --api-key-name)
      [[ $# -ge 2 ]] || usage_error "--api-key-name requires a name"
      API_KEY_NAME_OVERRIDE="$2"
      shift 2
      ;;
    --api-key-name=*)
      API_KEY_NAME_OVERRIDE="${1#--api-key-name=}"
      shift
      ;;
    --)
      shift
      while (( $# > 0 )); do
        POSITIONAL_ARGS+=("$1")
        shift
      done
      ;;
    -*)
      usage_error "unknown option: $1"
      ;;
    *)
      POSITIONAL_ARGS+=("$1")
      shift
      ;;
  esac
done

(( ${#POSITIONAL_ARGS[@]} <= 2 )) || usage_error "too many positional arguments"
[[ -z "$VARS_FILE" && ${#POSITIONAL_ARGS[@]} -ge 1 ]] && VARS_FILE="${POSITIONAL_ARGS[0]}"
[[ -z "$SECRET_KEY_OVERRIDE" && ${#POSITIONAL_ARGS[@]} -ge 2 ]] && SECRET_KEY_OVERRIDE="${POSITIONAL_ARGS[1]}"

VARS_FILE="${VARS_FILE:-$SCRIPT_DIR/intersight_deploy_validate_vars.txt}"
[[ -f "$VARS_FILE" ]] || { printf 'ERROR: variables file not found: %s\n' "$VARS_FILE" >&2; exit 1; }

# shellcheck disable=SC1090
source "$VARS_FILE"

resolve_local_path() {
  local path="$1"
  [[ -n "$path" ]] || return 1
  if [[ "$path" == /* ]]; then
    printf '%s\n' "$path"
  else
    printf '%s\n' "$SCRIPT_DIR/${path#./}"
  fi
}

default_api_key_file() {
  if [[ -f "$SCRIPT_DIR/API-Key.txt" ]]; then
    printf '%s\n' "$SCRIPT_DIR/API-Key.txt"
  elif [[ -f "$SCRIPT_DIR/API-Keys.txt" ]]; then
    printf '%s\n' "$SCRIPT_DIR/API-Keys.txt"
  else
    printf '%s\n' "$SCRIPT_DIR/API-Key.txt"
  fi
}

default_secret_key_file() {
  local prefix_id prefix_upper prefix_lower
  prefix_id="${PREFIX%-}"
  prefix_id="${prefix_id%_}"
  prefix_upper="$(printf '%s' "$prefix_id" | tr '[:lower:]' '[:upper:]')"
  prefix_lower="$(printf '%s' "$prefix_id" | tr '[:upper:]' '[:lower:]')"

  if [[ -n "$prefix_id" && -f "$SCRIPT_DIR/${prefix_id}-SecretKey.txt" ]]; then
    printf '%s\n' "$SCRIPT_DIR/${prefix_id}-SecretKey.txt"
  elif [[ -n "$prefix_upper" && -f "$SCRIPT_DIR/${prefix_upper}-SecretKey.txt" ]]; then
    printf '%s\n' "$SCRIPT_DIR/${prefix_upper}-SecretKey.txt"
  elif [[ -n "$prefix_lower" && -f "$SCRIPT_DIR/${prefix_lower}-SecretKey.txt" ]]; then
    printf '%s\n' "$SCRIPT_DIR/${prefix_lower}-SecretKey.txt"
  else
    printf '%s\n' "$SCRIPT_DIR/${prefix_id}-SecretKey.txt"
  fi
}

API_KEY_FILE="$(resolve_local_path "${API_KEY_FILE_OVERRIDE:-${API_KEY_FILE:-$(default_api_key_file)}}")"
API_KEY_NAME="${API_KEY_NAME_OVERRIDE:-${API_KEY_NAME:-${PREFIX%-}}}"
[[ -n "$API_KEY_NAME" ]] || { printf 'ERROR: API_KEY_NAME is empty and PREFIX is not set in %s\n' "$VARS_FILE" >&2; exit 1; }
[[ -f "$API_KEY_FILE" ]] || { printf 'ERROR: API key file not found: %s\n' "$API_KEY_FILE" >&2; exit 1; }

API_KEY_ID="$(
  awk -v name="$API_KEY_NAME" '
    $0 ~ /^[[:space:]]*#/ { next }
    NF >= 2 && $1 == name { print $2; found=1; exit }
    END { if (!found) exit 1 }
  ' "$API_KEY_FILE"
)" || {
  printf 'ERROR: API key name %s not found in %s\n' "$API_KEY_NAME" "$API_KEY_FILE" >&2
  exit 1
}

SECRET_KEY_PATH="${SECRET_KEY_OVERRIDE:-${SECRET_KEY_PATH:-$(default_secret_key_file)}}"
SECRET_KEY_PATH="$(resolve_local_path "$SECRET_KEY_PATH")"
[[ -n "${SECRET_KEY_PATH:-}" ]] || { printf 'ERROR: SECRET_KEY_PATH is required\n' >&2; exit 1; }
[[ -f "$SECRET_KEY_PATH" ]] || { printf 'ERROR: secret key file not found: %s\n' "$SECRET_KEY_PATH" >&2; exit 1; }

ORG_MOID=""
TARGET_COUNT="${OS_INSTALL_TARGET_COUNT:-${SERVER_PROFILE_COUNT:-5}}"

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || fail "Missing command: $1"
}

isctl_cmd() {
  isctl --intersight-api-key-id "$API_KEY_ID" --intersight-secret-key "$SECRET_KEY_PATH" "$@"
}

resolve_org_moid_strict() {
  local json count
  json="$(isctl_cmd get organization organization --filter "Name eq '$ORG_NAME'" -o json)"
  count="$(printf '%s' "$json" | jq 'length')"
  (( count == 1 )) || fail "Expected exactly one organization named '$ORG_NAME', found $count"
  ORG_MOID="$(printf '%s' "$json" | jq -r '.[0].Moid // empty')"
  [[ -n "$ORG_MOID" ]] || fail "Unable to resolve ORG_MOID"
}

build_profiles() {
  local i fmt n
  [[ "$TARGET_COUNT" =~ ^[0-9]+$ ]] || fail "TARGET_COUNT must be numeric"
  (( TARGET_COUNT >= 1 )) || fail "TARGET_COUNT must be at least 1"
  PROFILES=()
  fmt="%0${PROFILE_NAME_PAD_WIDTH}d"
  for (( i=1; i<=TARGET_COUNT; i++ )); do
    printf -v n "%s${fmt}" "$PROFILE_NAME_PREFIX" "$i"
    PROFILES+=("$n")
  done
}

os_config_file_for_index() {
  local idx="$1"
  printf '%s/%s%s%s\n' "${OS_CONFIG_DIR:-$SCRIPT_DIR}" "${OS_CONFIG_FILE_PREFIX:-sles16-server}" "$idx" "${OS_CONFIG_FILE_SUFFIX:-.yaml}"
}

os_config_name_for_index() {
  local idx="$1"
  printf '%s%s\n' "${OS_CONFIG_NAME_PREFIX:-sles16-server}" "$idx"
}

get_profile_moid() {
  local p="$1"
  isctl_cmd get server profile --filter "Name eq '$p' and Organization.Moid eq '$ORG_MOID'" -o json | jq -r '.[0].Moid // empty'
}

resolve_os_catalog_moid() {
  local wanted json
  if [[ -n "${OS_CATALOG_MOID:-}" ]]; then
    printf '%s\n' "$OS_CATALOG_MOID"
    return 0
  fi
  if [[ "${OS_CATALOG_NAME:-ORG}" == "ORG" ]]; then
    wanted="$ORG_MOID"
  else
    wanted="$OS_CATALOG_NAME"
  fi
  json="$(isctl_cmd get os catalog --filter "Name eq '$wanted'" -o json)"
  printf '%s' "$json" | jq -r --arg org "$ORG_MOID" '[.[] | select(((.PermissionResources // []) | map(.Moid // "") | index($org)) != null)][0].Moid // empty'
}

resolve_hcl_moid_by_version() {
  local ver="$1"
  isctl_cmd get hcl operatingsystem --filter "Version eq '$ver'" -o json | jq -r '.[0].Moid // empty'
}

resolve_software_repo_catalog_moid() {
  isctl_cmd get softwarerepository catalog -o json \
    | jq -r --arg org "$ORG_MOID" '[.[] | select(((.PermissionResources // []) | map(.Moid // "") | index($org)) != null) | select((.Name // "")=="user-catalog")][0].Moid // empty'
}

resolve_osdu_moid() {
  isctl_cmd get firmware serverconfigurationutilitydistributable -o json \
    | jq -r --arg org "$ORG_MOID" '
      ([.[] | select(((.PermissionResources // []) | map(.Moid // "") | index($org)) != null)] | sort_by(.CreateTime // "") | reverse | .[0].Moid)
      // ([.[] | select((.SharedScope // "")=="shared")] | sort_by(.CreateTime // "") | reverse | .[0].Moid)
      // empty
    '
}

ensure_os_configuration_files() {
  local catalog_moid h1 h2 dist idx cfg_file cfg_path cfg_name cfg_json cfg_moid body
  catalog_moid="$(resolve_os_catalog_moid)"
  [[ -n "$catalog_moid" ]] || fail "Unable to resolve OS catalog moid"

  h1="${OS_HCL_MOID_PRIMARY:-$(resolve_hcl_moid_by_version "$OS_HCL_VERSION_PRIMARY")}"
  [[ -n "$h1" ]] || fail "Unable to resolve primary HCL operating system moid for '$OS_HCL_VERSION_PRIMARY'"
  h2="${OS_HCL_MOID_SECONDARY:-}"
  if [[ -z "$h2" && -n "${OS_HCL_VERSION_SECONDARY:-}" ]]; then
    h2="$(resolve_hcl_moid_by_version "$OS_HCL_VERSION_SECONDARY")"
    [[ -n "$h2" ]] || fail "Unable to resolve secondary HCL operating system moid for '$OS_HCL_VERSION_SECONDARY'"
  fi
  dist="$(
    jq -c -n --arg m1 "$h1" --arg m2 "$h2" '
      [{"Moid":$m1,"ObjectType":"hcl.OperatingSystem"}]
      + (if $m2 == "" then [] else [{"Moid":$m2,"ObjectType":"hcl.OperatingSystem"}] end)
    '
  )"

  for (( idx=1; idx<=TARGET_COUNT; idx++ )); do
    cfg_path="$(os_config_file_for_index "$idx")"
    cfg_file="$(basename "$cfg_path")"
    [[ -f "$cfg_path" ]] || fail "Missing cloud-init file: $cfg_path"
    cfg_name="$(os_config_name_for_index "$idx")"

    cfg_json="$(isctl_cmd get os configurationfile --filter "Name eq '$cfg_name'" -o json)"
    cfg_moid="$(printf '%s' "$cfg_json" | jq -r --arg cm "$catalog_moid" '[.[] | select((.Catalog.Moid // "") == $cm)][0].Moid // empty')"

    body="$(jq -n \
      --arg name "$cfg_name" \
      --arg desc "Cloud-init for ${ORG_NAME} server${idx}" \
      --rawfile fc "$cfg_path" \
      --arg cm "$catalog_moid" \
      --argjson d "$dist" \
      '{Name:$name,Description:$desc,FileContent:$fc,Catalog:{Moid:$cm,ObjectType:"os.Catalog"},Distributions:$d}')"

    if [[ -z "$cfg_moid" ]]; then
      printf '%s' "$body" | isctl_cmd create os configurationfile --bodyformat json >/dev/null
      log "Created os configurationfile '$cfg_name' from '$cfg_file'"
    else
      printf '%s' "$body" | isctl_cmd update os configurationfile moid "$cfg_moid" --bodyformat json >/dev/null
      log "Updated os configurationfile '$cfg_name' from '$cfg_file'"
    fi
  done
}

resolve_or_create_os_image_moid() {
  local repo_catalog_moid all_json found_by_link found_by_name body vendor
  repo_catalog_moid="$(resolve_software_repo_catalog_moid)"
  [[ -n "$repo_catalog_moid" ]] || fail "Unable to resolve software repository catalog moid for org"
  vendor="$OS_IMAGE_VENDOR"

  all_json="$(isctl_cmd get softwarerepository operatingsystemfile -o json)"

  found_by_name="$(printf '%s' "$all_json" | jq -r --arg n "$OS_IMAGE_NAME" --arg cm "$repo_catalog_moid" '[.[] | select((.Name // "")==$n and (.Catalog.Moid // "")==$cm)][0].Moid // empty')"
  if [[ -n "$found_by_name" ]]; then
    printf '%s\n' "$found_by_name"
    return 0
  fi

  found_by_link="$(printf '%s' "$all_json" | jq -r --arg link "$VMEDIA_FILE_LOCATION" --arg cm "$repo_catalog_moid" --arg vendor "$vendor" '[.[] | select((.Catalog.Moid // "")==$cm and (.Source.LocationLink // "")==$link) | select(((.Vendor // "")|ascii_downcase) == ($vendor|ascii_downcase) or ((.Name // "")|ascii_downcase|contains($vendor|ascii_downcase)) )][0].Moid // empty')"
  if [[ -n "$found_by_link" ]]; then
    printf '%s\n' "$found_by_link"
    return 0
  fi

  body="$(jq -n \
    --arg name "$OS_IMAGE_NAME" \
    --arg desc "${vendor} OS image for ${ORG_NAME}" \
    --arg cm "$repo_catalog_moid" \
    --arg link "$VMEDIA_FILE_LOCATION" \
    --arg vendor "$vendor" \
    --arg version "$OS_HCL_VERSION_PRIMARY" \
    '{Name:$name,Description:$desc,Vendor:$vendor,Version:$version,Catalog:{Moid:$cm,ObjectType:"softwarerepository.Catalog"},Source:{ObjectType:"softwarerepository.HttpServer",LocationLink:$link,Username:""}}')"
  printf '%s' "$body" | isctl_cmd create softwarerepository operatingsystemfile --bodyformat json >/dev/null

  all_json="$(isctl_cmd get softwarerepository operatingsystemfile --filter "Name eq '$OS_IMAGE_NAME'" -o json)"
  printf '%s' "$all_json" | jq -r --arg cm "$repo_catalog_moid" '[.[] | select((.Catalog.Moid // "")==$cm)][0].Moid // empty'
}

resolve_os_image_moid_readonly() {
  local repo_catalog_moid all_json found_by_name found_by_link vendor
  repo_catalog_moid="$(resolve_software_repo_catalog_moid)"
  [[ -n "$repo_catalog_moid" ]] || return 0
  vendor="$OS_IMAGE_VENDOR"

  all_json="$(isctl_cmd get softwarerepository operatingsystemfile -o json)"
  found_by_name="$(printf '%s' "$all_json" | jq -r --arg n "$OS_IMAGE_NAME" --arg cm "$repo_catalog_moid" '[.[] | select((.Name // "")==$n and (.Catalog.Moid // "")==$cm)][0].Moid // empty')"
  if [[ -n "$found_by_name" ]]; then
    printf '%s\n' "$found_by_name"
    return 0
  fi

  found_by_link="$(printf '%s' "$all_json" | jq -r --arg link "$VMEDIA_FILE_LOCATION" --arg cm "$repo_catalog_moid" --arg vendor "$vendor" '[.[] | select((.Catalog.Moid // "")==$cm and (.Source.LocationLink // "")==$link) | select(((.Vendor // "")|ascii_downcase) == ($vendor|ascii_downcase) or ((.Name // "")|ascii_downcase|contains($vendor|ascii_downcase)) )][0].Moid // empty')"
  printf '%s\n' "$found_by_link"
}

profile_server_moid() {
  local p="$1" json
  json="$(isctl_cmd get server profile --filter "Name eq '$p' and Organization.Moid eq '$ORG_MOID'" -o json)"
  printf '%s' "$json" | jq -r '.[0].AssignedServer.Moid // .[0].AssociatedServer.Moid // empty'
}

validate_os_install_prereqs() {
  local ok=true catalog_moid repo_catalog_moid osdu_moid image_moid h1 h2 idx
  local cfg_path cfg_name cfg_moid profile_name profile_moid server_moid vd_count boot_moid

  log "Running non-destructive OS install validation"
  log "Target count: $TARGET_COUNT"

  catalog_moid="$(resolve_os_catalog_moid)"
  if [[ -n "$catalog_moid" ]]; then
    log "Resolved OS catalog moid=$catalog_moid"
  else
    ok=false
    log "Missing OS catalog for OS_CATALOG_NAME='${OS_CATALOG_NAME:-ORG}'"
  fi

  repo_catalog_moid="$(resolve_software_repo_catalog_moid)"
  if [[ -n "$repo_catalog_moid" ]]; then
    log "Resolved software repository user-catalog moid=$repo_catalog_moid"
  else
    ok=false
    log "Missing software repository user-catalog for org '$ORG_NAME'"
  fi

  h1="${OS_HCL_MOID_PRIMARY:-$(resolve_hcl_moid_by_version "$OS_HCL_VERSION_PRIMARY")}"
  h2="${OS_HCL_MOID_SECONDARY:-}"
  if [[ -z "$h2" && -n "${OS_HCL_VERSION_SECONDARY:-}" ]]; then
    h2="$(resolve_hcl_moid_by_version "$OS_HCL_VERSION_SECONDARY")"
  fi
  [[ -n "$h1" ]] || { ok=false; log "Missing HCL OS version '$OS_HCL_VERSION_PRIMARY'"; }
  if [[ -n "${OS_HCL_VERSION_SECONDARY:-}" || -n "${OS_HCL_MOID_SECONDARY:-}" ]]; then
    [[ -n "$h2" ]] || { ok=false; log "Missing secondary HCL OS version '${OS_HCL_VERSION_SECONDARY:-}'"; }
  else
    log "No secondary HCL OS version configured; using primary HCL distribution only"
  fi

  osdu_moid="$(resolve_osdu_moid)"
  [[ -n "$osdu_moid" ]] || { ok=false; log "Missing firmware server configuration utility distributable (OSDU)"; }

  image_moid="$(resolve_os_image_moid_readonly)"
  if [[ -n "$image_moid" ]]; then
    log "Resolved OS image '$OS_IMAGE_NAME' moid=$image_moid"
  else
    log "OS image '$OS_IMAGE_NAME' not found; normal install mode would try to create it from '$OS_IMAGE_LINK'"
  fi

  boot_moid="$(isctl_cmd get boot precisionpolicy --filter "Name eq '$BOOT_POLICY_NAME' and Organization.Moid eq '$ORG_MOID'" -o json | jq -r '.[0].Moid // empty')"
  [[ -n "$boot_moid" ]] || { ok=false; log "Missing boot policy '$BOOT_POLICY_NAME'"; }

  for (( idx=1; idx<=TARGET_COUNT; idx++ )); do
    cfg_path="$(os_config_file_for_index "$idx")"
    cfg_name="$(os_config_name_for_index "$idx")"
    if [[ -f "$cfg_path" ]]; then
      log "Found local cloud-init file '$cfg_path'"
    else
      ok=false
      log "Missing local cloud-init file '$cfg_path'"
    fi

    if [[ -n "$catalog_moid" ]]; then
      cfg_moid="$(resolve_cfg_moid "$cfg_name" "$catalog_moid")"
      if [[ -n "$cfg_moid" ]]; then
        log "Resolved existing OS ConfigurationFile '$cfg_name' moid=$cfg_moid"
      else
        log "OS ConfigurationFile '$cfg_name' not found; normal install mode would upload it"
      fi
    fi

    profile_name="${PROFILES[$((idx-1))]}"
    profile_moid="$(get_profile_moid "$profile_name")"
    if [[ -z "$profile_moid" ]]; then
      ok=false
      log "Missing server profile '$profile_name'"
      continue
    fi
    server_moid="$(profile_server_moid "$profile_name")"
    if [[ -z "$server_moid" ]]; then
      ok=false
      log "Server profile '$profile_name' has no assigned/associated server"
      continue
    fi
    vd_count="$(
      isctl_cmd get storage virtualdrive -o json \
        | jq --arg s "$server_moid" '[.[] | select(((.Ancestors // []) | map(.Moid // "") | index($s)) != null)] | length'
    )"
    if [[ "$vd_count" -gt 0 ]]; then
      log "Profile '$profile_name' server moid=$server_moid has $vd_count virtual drive object(s)"
    else
      ok=false
      log "Profile '$profile_name' server moid=$server_moid has no visible virtual drive objects for install target resolution"
    fi
  done

  if [[ "$ok" == true ]]; then
    log "OS install validation PASSED"
  else
    fail "OS install validation FAILED"
  fi
}

resolve_cfg_moid() {
  local cfg_name="$1" catalog_moid="$2" json
  json="$(isctl_cmd get os configurationfile --filter "Name eq '$cfg_name'" -o json)"
  printf '%s' "$json" | jq -r --arg cm "$catalog_moid" '[.[] | select((.Catalog.Moid // "") == $cm)][0].Moid // empty'
}

resolve_install_target_json() {
  local server_moid="$1" vds vd_name vd_id
  vds="$(isctl_cmd get storage virtualdrive -o json \
    | jq -c --arg s "$server_moid" '[.[] | select(((.Ancestors // []) | map(.Moid // "") | index($s)) != null)]')"
  vd_name="$(printf '%s' "$vds" | jq -r '(
      [ .[] | select(((.Name // "") | ascii_downcase | contains("boot")) and ((.VirtualDriveId // -1) == 0)) ][0].Name
    ) // (
      [ .[] | select((.VirtualDriveId // -1) == 0) ][0].Name
    ) // (
      .[0].Name
    ) // empty')"
  vd_id="$(printf '%s' "$vds" | jq -r '(
      [ .[] | select(((.Name // "") | ascii_downcase | contains("boot")) and ((.VirtualDriveId // -1) == 0)) ][0].VirtualDriveId
    ) // (
      [ .[] | select((.VirtualDriveId // -1) == 0) ][0].VirtualDriveId
    ) // (
      .[0].VirtualDriveId
    ) // 0')"
  [[ -n "$vd_name" ]] || fail "Unable to resolve install target virtual drive for server '$server_moid'"

  jq -c -n --arg n "$vd_name" --arg id "$vd_id" --arg slot "$BOOT_LOCALDISK_SLOT" '{
    ClassId:"os.VirtualDrive",
    ObjectType:"os.VirtualDrive",
    Id:$id,
    Name:$n,
    StorageControllerSlotId:$slot
  }'
}

cancel_active_os_install_workflows_for_server() {
  local server_moid="$1" rows wf status
  rows="$(isctl_cmd get os install --filter "Organization.Moid eq '$ORG_MOID'" -o json \
    | jq -r --arg s "$server_moid" '[.[] | select((.Server.Moid // "") == $s and (.WorkflowInfo.Moid // "") != "")] | sort_by(.CreateTime) | reverse | .[] | .WorkflowInfo.Moid' \
    | awk '!seen[$0]++')"

  [[ -n "$rows" ]] || return 0

  while IFS= read -r wf; do
    [[ -n "$wf" ]] || continue
    status="$(isctl_cmd get workflow workflowinfo moid "$wf" -o json | jq -r '.Status // ""')"
    case "$status" in
      RUNNING|WAITING|NOT_STARTED|IN_PROGRESS)
        log "Cancelling active OS install workflow '$wf' on server '$server_moid' (status=$status)"
        isctl_cmd update workflow workflowinfo moid "$wf" --Action Cancel >/dev/null || true
        ;;
    esac
  done <<< "$rows"
}

start_os_install_jobs() {
  local catalog_moid image_moid osdu_moid idx p server_moid cfg_name cfg_moid job_name attempt row state wf_moid install_target
  catalog_moid="$(resolve_os_catalog_moid)"
  [[ -n "$catalog_moid" ]] || fail "Unable to resolve OS catalog moid"

  image_moid="$(resolve_or_create_os_image_moid)"
  [[ -n "$image_moid" ]] || fail "Unable to resolve/create OS image moid"

  osdu_moid="$(resolve_osdu_moid)"
  [[ -n "$osdu_moid" ]] || fail "Unable to resolve OSDU moid"

  RUN_PREFIX="${OS_INSTALL_NAME_PREFIX}wf-$(date +%m%d-%H%M%S)-"
  log "OS install job prefix: $RUN_PREFIX"

  for (( idx=1; idx<=TARGET_COUNT; idx++ )); do
    p="${PROFILES[$((idx-1))]}"
    server_moid="$(profile_server_moid "$p")"
    [[ -n "$server_moid" ]] || fail "Profile '$p' has no assigned server"
    cancel_active_os_install_workflows_for_server "$server_moid"
    install_target="$(resolve_install_target_json "$server_moid")"

    cfg_name="$(os_config_name_for_index "$idx")"
    cfg_moid="$(resolve_cfg_moid "$cfg_name" "$catalog_moid")"
    [[ -n "$cfg_moid" ]] || fail "Unable to resolve os configuration file moid for '$cfg_name'"

    for attempt in 1 2; do
      printf -v job_name "%s%02d" "$RUN_PREFIX" "$idx"
      if (( attempt == 2 )); then
        printf -v job_name "%s%02d-retry" "$RUN_PREFIX" "$idx"
      fi

      isctl_cmd create os install \
        --Name "$job_name" \
        --Organization "{\"Moid\":\"$ORG_MOID\"}" \
        --InstallMethod "${OS_INSTALL_METHOD:-vMedia}" \
        --Server "{\"Moid\":\"$server_moid\",\"ObjectType\":\"compute.Blade\"}" \
        --InstallTarget "$install_target" \
        --Image "{\"Moid\":\"$image_moid\",\"ObjectType\":\"softwarerepository.OperatingSystemFile\"}" \
        --ConfigurationFile "{\"Moid\":\"$cfg_moid\",\"ObjectType\":\"os.ConfigurationFile\"}" \
        --OsduImage "{\"Moid\":\"$osdu_moid\",\"ObjectType\":\"firmware.ServerConfigurationUtilityDistributable\"}" \
        --Answers '{"Source":"Template"}' >/dev/null

      sleep 2
      row="$(isctl_cmd get os install --filter "Name eq '$job_name' and Organization.Moid eq '$ORG_MOID'" -o json)"
      state="$(printf '%s' "$row" | jq -r '.[0].OperState // ""')"
      wf_moid="$(printf '%s' "$row" | jq -r '.[0].WorkflowInfo.Moid // ""')"
      if [[ "$state" == "CompletedError" && -z "$wf_moid" && "$attempt" -eq 1 ]]; then
        log "Job '$job_name' failed immediately without workflow reference. Retrying once."
        continue
      fi

      [[ "$state" != "CompletedError" ]] || fail "Job '$job_name' failed immediately (OperState=CompletedError)"
      JOB_NAMES+=("$job_name")
      log "Created os install job '$job_name' for profile '$p'"
      break
    done

    (( ${#JOB_NAMES[@]} == idx )) || fail "Unable to create a valid os install job for profile '$p'"
  done
}

monitor_requests_view_equivalent() {
  local timeout poll deadline now done_count fail_count i name row job_state wf_moid wf_status task_status task_reason
  timeout="${OS_INSTALL_TIMEOUT_SEC:-14400}"
  poll="${OS_INSTALL_POLL_SEC:-30}"
  deadline=$(( $(date +%s) + timeout ))

  log "Monitoring request/workflow status (backend of Intersight Requests view)"
  while :; do
    done_count=0
    fail_count=0
    i=0
    for name in "${JOB_NAMES[@]}"; do
      i=$(( i + 1 ))
      row="$(isctl_cmd get os install --filter "Name eq '$name' and Organization.Moid eq '$ORG_MOID'" -o json)"
      job_state="$(printf '%s' "$row" | jq -r '.[0].OperState // "Missing"')"
      wf_moid="$(printf '%s' "$row" | jq -r '.[0].WorkflowInfo.Moid // empty')"
      wf_status=""
      task_status=""
      task_reason=""
      if [[ -n "$wf_moid" ]]; then
        wf_status="$(isctl_cmd get workflow workflowinfo moid "$wf_moid" -o json | jq -r '.Status // ""')"
        task_status="$(isctl_cmd get workflow taskinfo --filter "WorkflowInfo.Moid eq '$wf_moid'" -o json | jq -r '[.[] | select(.Name=="InstallOSIMM")][0].Status // ""')"
        task_reason="$(isctl_cmd get workflow taskinfo --filter "WorkflowInfo.Moid eq '$wf_moid'" -o json | jq -r '[.[] | select(.Name=="InstallOSIMM")][0].FailureReason // ""')"
      fi

      log "$name: osInstall=$job_state requestStatus=$wf_status installTask=$task_status reason='${task_reason}'"

      case "$wf_status" in
        COMPLETED)
          done_count=$(( done_count + 1 ))
          ;;
        FAILED)
          done_count=$(( done_count + 1 ))
          fail_count=$(( fail_count + 1 ))
          ;;
      esac

      if [[ -z "$wf_status" ]]; then
        case "$job_state" in
          CompletedError)
            done_count=$(( done_count + 1 ))
            fail_count=$(( fail_count + 1 ))
            ;;
          CompletedOk)
            done_count=$(( done_count + 1 ))
            ;;
        esac
      fi
    done

    if (( done_count == TARGET_COUNT )); then
      (( fail_count == 0 )) || fail "OS install workflow failed on ${fail_count}/${TARGET_COUNT} node(s)"
      log "All ${TARGET_COUNT} OS install requests completed successfully"
      return 0
    fi

    now="$(date +%s)"
    (( now < deadline )) || fail "Timed out monitoring OS install requests after ${timeout}s"
    sleep "$poll"
  done
}

main() {
  need_cmd isctl
  need_cmd jq
  [[ -n "${OS_IMAGE_VENDOR:-}" ]] || fail "OS_IMAGE_VENDOR must be set in $VARS_FILE"

  resolve_org_moid_strict
  build_profiles
  JOB_NAMES=()

  log "Organization: $ORG_NAME (ORG_MOID=$ORG_MOID)"
  log "Variables file: $VARS_FILE"
  log "API key file: $API_KEY_FILE (entry: $API_KEY_NAME)"
  log "Secret key: $SECRET_KEY_PATH"
  log "Profiles: ${PROFILES[*]}"
  log "Cloud-init source: ${OS_CONFIG_DIR:-$SCRIPT_DIR}/${OS_CONFIG_FILE_PREFIX:-sles16-server}<index>${OS_CONFIG_FILE_SUFFIX:-.yaml}"

  if [[ "$VALIDATE_ONLY" == "true" ]]; then
    validate_os_install_prereqs
    return 0
  fi

  if [[ "$PREPARE_ONLY" == "true" ]]; then
    validate_os_install_prereqs
    ensure_os_configuration_files
    resolve_or_create_os_image_moid >/dev/null
    log "OS install preparation completed; no OS install jobs were started"
    return 0
  fi

  ensure_os_configuration_files
  start_os_install_jobs
  monitor_requests_view_equivalent

  log "OS install workflow execution finished"
}

main "$@"
