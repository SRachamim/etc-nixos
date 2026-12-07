---
name: set-igw-g
description: Resolves the environment and organisation from an Azure DevOps work item, looks up the full environment name on Sunday, constructs the Internal Gateway URL, and sets INTERNAL_GATEWAY in the @fg/gql-api .env file. Use when given a ticket ID or URL to configure the internal gateway for local development.
disable-model-invocation: true
---

# Set IGW

Given a ticket ID or URL, resolve the environment and organisation from the Azure DevOps work item, look up the full environment name on Sunday, construct the Internal Gateway URL, and set `INTERNAL_GATEWAY` in the `@fg/gql-api` `.env` file.

## Input

Accept **any** of the following:

1. **Ticket ID** -- a numeric Azure DevOps work item ID (e.g. `108750`).
2. **Ticket URL** -- a full ADO URL (e.g. `https://dev.azure.com/FundGuard/.../_workitems/edit/108750`). Extract the numeric ID from the URL.
3. **No argument** -- take the ID from the current branch name (`<type>/<id>-<slug>`) and tell the user which one was used. If the branch has no ID, ask.

## Steps

### 1. Fetch the work item

Call `get_work_item` with `workItemId: <ticket ID>`. The response includes custom fields under `customFields`.

Extract:

| Field | Purpose |
|-------|---------|
| `Microsoft.VSTS.CMMI.FoundInEnvironment` | Short environment name (e.g. `UAT261`) |
| `Custom.Org` | Organisation (e.g. `RBC-UAT`) |

If `FoundInEnvironment` is missing or empty (common on Tasks), scan the description and repro steps for an environment the ticket names (e.g. "env uat264"). If exactly one is named, use it and tell the user where it came from. Otherwise, ask the user which environment to target. If `Custom.Org` is missing, note it but continue -- it is informational, not required for the IGW URL.

### 2. Resolve the full environment name from Sunday

Call `sunday_list_environments` with `search: <short environment name>` (lowercase). The `name` field of each returned environment is its full environment name.

If the Sunday MCP tool is unavailable, fall back to the browser: navigate to `https://sunday.fundguard.io/fundguard/environments`, wait for the environment cards to load, use `browser_search` to find the short name (case-insensitive), and read the matching card heading.

Environment names follow the pattern `<short-name>-<region>-<date>` (e.g. `uat261-ca-central-1-2026-01-06`).

If multiple environments match the prefix (the same short name may appear in different regions or categories), present all matches and ask the user to pick one.

### 3. Construct the IGW URL

Strip the trailing date suffix (matching `-\d{4}-\d{2}-\d{2}$`) from the full environment name to get the base name. Construct the IGW URL:

```
http://internal-gateway-<base-name>.fundguard.io
```

Example: `uat261-ca-central-1-2026-01-06` → base name `uat261-ca-central-1` → `http://internal-gateway-uat261-ca-central-1.fundguard.io`.

### 4. Set INTERNAL_GATEWAY

Locate the `.env` file at `packages/apps/gql-api/.env` relative to the workspace root (the workspace is expected to be the `client` directory of an fgrepo worktree). If the file already contains an `INTERNAL_GATEWAY=` line, replace the value. Otherwise, append the line.

Set:

```
INTERNAL_GATEWAY=<constructed IGW URL>
```

### 5. Confirm

Display to the user:

```
## IGW Updated

| Field | Value |
|-------|-------|
| **Ticket** | #<id> -- <title> |
| **Environment** | <full Sunday environment name> |
| **Org** | <Custom.Org value or "not set"> |
| **IGW URL** | <constructed URL> |
| **File** | <absolute path to .env> |
```

### 6. Evolve

Follow the **capture-improvement-g** skill.
