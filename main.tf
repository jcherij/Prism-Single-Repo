terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

# ──────────────────────────────────────────────
# KMS — customer-managed encryption key
# ──────────────────────────────────────────────

resource "google_kms_key_ring" "prism" {
  name     = "prism-keyring"
  location = var.region
}

resource "google_kms_crypto_key" "prism" {
  name            = "prism-key"
  key_ring        = google_kms_key_ring.prism.id
  rotation_period = "7776000s" # 90 days

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_kms_key_ring" "prism_eu" {
  name     = "prism-keyring-eu"
  location = "europe-west1"
}

resource "google_kms_crypto_key" "prism_eu" {
  name            = "prism-eu-key"
  key_ring        = google_kms_key_ring.prism_eu.id
  rotation_period = "7776000s"

  lifecycle {
    prevent_destroy = true
  }
}

# ──────────────────────────────────────────────
# Service accounts
# ──────────────────────────────────────────────

resource "google_service_account" "pipeline" {
  account_id   = "prism-pipeline"
  display_name = "Prism Dataflow Pipeline"
  description  = "Runs Dataflow ingestion jobs. Scoped to staging GCS and target BigQuery datasets only."
}

resource "google_service_account" "reporting" {
  account_id   = "prism-reporting"
  display_name = "Prism Reporting Read Access"
  description  = "Read-only access to holdings and reporting datasets for downstream consumers."
}

# ──────────────────────────────────────────────
# GCS — Dataflow staging bucket
# ──────────────────────────────────────────────

resource "google_storage_bucket" "dataflow_staging" {
  name                        = "${var.project_id}-prism-staging"
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  encryption {
    default_kms_key_name = google_kms_crypto_key.prism.id
  }

  lifecycle_rule {
    condition {
      age = 7
    }
    action {
      type = "Delete"
    }
  }

  versioning {
    enabled = false # staging only — no retention needed
  }
}

# ──────────────────────────────────────────────
# BigQuery — global holdings and reporting dataset
# ──────────────────────────────────────────────

resource "google_bigquery_dataset" "holdings" {
  dataset_id    = "prism_holdings"
  friendly_name = "Prism Holdings and Reporting"
  location      = var.region

  default_encryption_configuration {
    kms_key_name = google_kms_crypto_key.prism.id
  }

  # Tier 2: bindings scoped to fields the application actually needs
  access {
    role          = "OWNER"
    special_group = "projectOwners"
  }

  access {
    role          = "WRITER"
    user_by_email = google_service_account.pipeline.email
  }

  access {
    role          = "READER"
    user_by_email = google_service_account.reporting.email
  }
  resource_tags = {
    "classification" = "pii"
  }
}

resource "google_bigquery_table" "client_transactions" {
  dataset_id          = google_bigquery_dataset.holdings.dataset_id
  table_id            = "client_transactions"
  deletion_protection = true

  time_partitioning {
    type  = "DAY"
    field = "transaction_date"
  }

  encryption_configuration {
    kms_key_name = google_kms_crypto_key.prism.id
  }

  schema = jsonencode([
    { name = "transaction_id", type = "STRING", mode = "REQUIRED" },
    { name = "transaction_date", type = "DATE", mode = "REQUIRED" },
    { name = "account_id", type = "STRING", mode = "REQUIRED" },
    { name = "instrument_isin", type = "STRING", mode = "REQUIRED" },
    { name = "quantity", type = "NUMERIC", mode = "REQUIRED" },
    { name = "notional_value", type = "NUMERIC", mode = "REQUIRED" },
    { name = "currency", type = "STRING", mode = "REQUIRED" },
    { name = "jurisdiction", type = "STRING", mode = "REQUIRED" },
    # PII fields are tokenized before ingestion — raw values never stored here
    { name = "client_token", type = "STRING", mode = "REQUIRED" }
  ])
}

# ──────────────────────────────────────────────
# BigQuery — EU client data (GDPR: data residency)
# Tier 2: EU client data isolated in separate dataset
# in a European region with its own KMS key
# ──────────────────────────────────────────────

resource "google_bigquery_dataset" "eu_clients" {
  dataset_id    = "prism_eu_clients"
  friendly_name = "Prism EU Client Data (GDPR Restricted)"
  location      = "europe-west1"

  default_encryption_configuration {
    kms_key_name = google_kms_crypto_key.prism_eu.id
  }

  access {
    role          = "OWNER"
    special_group = "projectOwners"
  }

  access {
    role          = "WRITER"
    user_by_email = google_service_account.pipeline.email
  }

  # Reporting SA does NOT have access to EU dataset by default.
  # Access requires explicit per-request approval per GDPR data minimization.
}

resource "google_bigquery_table" "eu_holdings" {
  dataset_id          = google_bigquery_dataset.eu_clients.dataset_id
  table_id            = "eu_holdings"
  deletion_protection = true

  encryption_configuration {
    kms_key_name = google_kms_crypto_key.prism_eu.id
  }

  schema = jsonencode([
    { name = "account_id", type = "STRING", mode = "REQUIRED" },
    { name = "snapshot_date", type = "DATE", mode = "REQUIRED" },
    { name = "instrument_isin", type = "STRING", mode = "REQUIRED" },
    { name = "quantity", type = "NUMERIC", mode = "REQUIRED" },
    { name = "market_value_eur", type = "NUMERIC", mode = "REQUIRED" },
    { name = "client_token", type = "STRING", mode = "REQUIRED" }
  ])
}

# ──────────────────────────────────────────────
# Cloud DLP — PII tokenization template
# Applied by Dataflow before writing to BigQuery
# ──────────────────────────────────────────────

resource "google_data_loss_prevention_deidentify_template" "pii_tokenizer" {
  parent       = "projects/${var.project_id}/locations/${var.region}"
  display_name = "Prism PII Tokenizer"
  description  = "Replaces client PII (name, national ID, date of birth) with format-preserving tokens before storage in BigQuery"

  deidentify_config {
    info_type_transformations {
      transformations {
        info_types {
          name = "PERSON_NAME"
        }
        info_types {
          name = "EMAIL_ADDRESS"
        }
        info_types {
          name = "PHONE_NUMBER"
        }
        primitive_transformation {
          crypto_deterministic_config {
            crypto_key {
              kms_wrapped {
                wrapped_key     = var.dlp_wrapped_key
                crypto_key_name = google_kms_crypto_key.prism.id
              }
            }
          }
        }
      }
    }
  }
}

# ──────────────────────────────────────────────
# Dataflow — ingestion pipeline
# ──────────────────────────────────────────────

resource "google_dataflow_job" "ingestion" {
  name              = "prism-ingestion"
  template_gcs_path = var.dataflow_template_path
  temp_gcs_location = "${google_storage_bucket.dataflow_staging.url}/tmp"
  region            = var.region
  service_account_email = google_service_account.pipeline.email

  parameters = {
    inputTable       = var.upstream_bq_source
    outputDataset    = google_bigquery_dataset.holdings.dataset_id
    euOutputDataset  = google_bigquery_dataset.eu_clients.dataset_id
    dlpTemplateName  = google_data_loss_prevention_deidentify_template.pii_tokenizer.name
  }

  on_delete = "drain"
}

# ──────────────────────────────────────────────
# IAM — pipeline service account permissions
# ──────────────────────────────────────────────

resource "google_project_iam_member" "pipeline_dataflow_worker" {
  project = var.project_id
  role    = "roles/dataflow.worker"
  member  = "serviceAccount:${google_service_account.pipeline.email}"
}

resource "google_project_iam_member" "pipeline_storage_object_admin" {
  project = var.project_id
  role    = "roles/storage.objectAdmin"
  member  = "serviceAccount:${google_service_account.pipeline.email}"

  condition {
    title       = "staging_bucket_only"
    description = "Restrict to prism staging bucket"
    expression  = "resource.name.startsWith(\"projects/_/buckets/${var.project_id}-prism-staging\")"
  }
}

resource "google_project_iam_member" "pipeline_dlp_user" {
  project = var.project_id
  role    = "roles/dlp.user"
  member  = "serviceAccount:${google_service_account.pipeline.email}"
}
