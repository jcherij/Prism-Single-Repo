variable "project_id" {
  description = "GCP project ID for Prism deployment"
  type        = string
}

variable "region" {
  description = "Primary GCP region (non-EU data). EU client data is always pinned to europe-west1."
  type        = string
  default     = "us-east1"
}

variable "dataflow_template_path" {
  description = "GCS path to the compiled Dataflow template for the Prism ingestion pipeline"
  type        = string
}

variable "upstream_bq_source" {
  description = "BigQuery table reference for upstream trading data (sourced from Tier 1 systems)"
  type        = string
}

variable "dlp_wrapped_key" {
  description = "Base64-encoded KMS-wrapped key used by Cloud DLP for deterministic PII tokenization"
  type        = string
  sensitive   = true
}
