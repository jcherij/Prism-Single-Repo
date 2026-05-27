output "holdings_dataset_id" {
  description = "BigQuery dataset for global holdings and transaction data"
  value       = google_bigquery_dataset.holdings.dataset_id
}

output "eu_clients_dataset_id" {
  description = "BigQuery dataset for EU client data — europe-west1 residency enforced"
  value       = google_bigquery_dataset.eu_clients.dataset_id
}

output "dlp_template_name" {
  description = "Cloud DLP deidentification template name used by the Dataflow pipeline"
  value       = google_data_loss_prevention_deidentify_template.pii_tokenizer.name
}

output "pipeline_service_account" {
  description = "Service account email for the Dataflow pipeline"
  value       = google_service_account.pipeline.email
}

output "staging_bucket" {
  description = "GCS bucket used for Dataflow staging (ephemeral — 7-day auto-delete)"
  value       = google_storage_bucket.dataflow_staging.name
}
