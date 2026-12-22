# IAM bindings granted to a roleset's service account, in the HCL form
# accepted by `gcp/roleset/<name>` (the `bindings` field also accepts JSON).
#
# Least privilege: one dataset, read-only. Replace the placeholders with the
# non-production project and dataset you are targeting. When this file changes,
# re-apply the roleset; Vault revokes secrets generated under the old bindings.

resource "//bigquery.googleapis.com/projects/<GCP_PROJECT_ID>/datasets/<BQ_DATASET_ID>" {
  roles = [
    "roles/bigquery.dataViewer",
  ]
}
