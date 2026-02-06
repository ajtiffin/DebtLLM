################################################################################
# DEBT AGREEMENT EXTRACTION USING DIRECT GEMINI API
#
# This script sends PDFs directly to Gemini (vision-capable endpoint) and:
# 1. Encodes each PDF as base64
# 2. Sends the PDF + extraction prompt to Gemini
# 3. Parses JSON response into a clean dataframe
#
# Prerequisites:
# - GEMINI_API_KEY in environment variables
# - debtprompt.txt with extraction guidelines
# - PDFs in a "Debt docs" folder
################################################################################

# Load required libraries
library(httr2)     # HTTP requests
library(jsonlite)  # JSON parsing
library(tidyverse) # Data manipulation
library(base64enc) # Base64 encoding for PDF upload

# -----------------------------------------------------------------------------
# SETUP: Gemini API key and prompt
# -----------------------------------------------------------------------------

# Load Gemini API key
API_KEY <- Sys.getenv("GEMINI_API_KEY")

if (API_KEY == "") {
  stop("GEMINI_API_KEY environment variable not set.")
}

# Load the extraction guidelines
extraction_prompt <- readLines("debtprompt.txt") |>
  paste(collapse = "\n")

# -----------------------------------------------------------------------------
# HELPERS
# -----------------------------------------------------------------------------

# Convert PDF to base64 (required for Gemini inline_data)
pdf_to_base64 <- function(pdf_path) {
  tryCatch(
    {
      base64encode(pdf_path)
    },
    error = function(e) {
      cat(sprintf("  Failed to encode PDF: %s\n", e$message))
      NULL
    }
  )
}

# Format elapsed time as h/m/s (for easy comparison with gateway workflow)
format_elapsed <- function(start_time, end_time) {
  elapsed_secs <- as.numeric(difftime(end_time, start_time, units = "secs"))
  hours <- floor(elapsed_secs / 3600)
  minutes <- floor((elapsed_secs %% 3600) / 60)
  seconds <- round(elapsed_secs %% 60, 1)

  if (hours > 0) {
    sprintf("%dh %dm %.1fs", hours, minutes, seconds)
  } else if (minutes > 0) {
    sprintf("%dm %.1fs", minutes, seconds)
  } else {
    sprintf("%.1fs", seconds)
  }
}

# Send PDF directly to Gemini API
call_gemini_api_with_pdf <- function(pdf_path, pdf_name) {
  cat("  Encoding PDF...\n")

  pdf_base64 <- pdf_to_base64(pdf_path)

  if (is.null(pdf_base64)) {
    return(NULL)
  }

  # Build request with PDF
  request_body <- list(
    contents = list(
      list(
        parts = list(
          list(
            text = sprintf(
              "%s\n\nExtract debt agreement information from the attached PDF document (%s).\n\nReturn ONLY a valid JSON object with these exact field names (use 'Not specified' when data is missing): borrower, lender, facility_amount, currency, purpose, interest_structure, margin, reference_rate, interest_payment_dates, final_maturity_date, repayment_terms, fees, security, personal_guarantor, agreement_signed_date, first_disbursement_date, last_payment_date, source_file.\n\nSet source_file to '%s'.",
              extraction_prompt,
              pdf_name,
              pdf_name
            )
          ),
          list(
            inline_data = list(
              mime_type = "application/pdf",
              data = pdf_base64
            )
          )
        )
      )
    )
  )

  tryCatch(
    {
      cat("  Sending to Gemini...\n")

      response <- request(
        "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent"
      ) |>
        req_headers("Content-Type" = "application/json") |>
        req_url_query(key = API_KEY) |>
        req_body_json(request_body) |>
        req_perform()

      resp_body_json(response)$candidates[[1]]$content$parts[[1]]$text
    },
    error = function(e) {
      warning(sprintf("API error for %s: %s", pdf_name, e$message))
      NULL
    }
  )
}

# -----------------------------------------------------------------------------
# PARSE AND NORMALIZE OUTPUT
# -----------------------------------------------------------------------------

# Parse JSON text into an R object
parse_gemini_response <- function(response_text) {
  if (is.null(response_text)) {
    return(NULL)
  }

  tryCatch(
    {
      cleaned_text <- response_text |>
        str_trim() |>
        str_remove("^```json\\s*") |>
        str_remove("\\s*```$") |>
        str_remove("^```\\s*") |>
        str_remove("\\s*```$")

      fromJSON(cleaned_text)
    },
    error = function(e) {
      warning(sprintf("Failed to parse JSON: %s", e$message))
      NULL
    }
  )
}

# Normalize field names to lowercase and flatten lists to character
normalize_fields <- function(x) {
  names(x) <- tolower(names(x))
  x <- lapply(x, function(field) {
    if (is.list(field)) {
      paste(unlist(field), collapse = "; ")
    } else {
      as.character(field)
    }
  })
  x
}

# -----------------------------------------------------------------------------
# MAIN EXTRACTION FUNCTION
# -----------------------------------------------------------------------------
# Process all PDFs in a folder
extract_debt_agreements <- function(
  pdf_directory,
  output_file = "debt_agreements.json"
) {
  pdf_files <- list.files(pdf_directory, pattern = "\\.pdf$", full.names = TRUE)

  if (length(pdf_files) == 0) {
    stop(sprintf("No PDF files found in %s", pdf_directory))
  }

  results <- list()
  total_start <- Sys.time()
  cat(sprintf("\n📋 Starting extraction of %d PDF(s)...\n\n", length(pdf_files)))

  for (i in seq_along(pdf_files)) {
    pdf_path <- pdf_files[i]
    pdf_name <- basename(pdf_path)

    cat(sprintf("[%d/%d] Processing: %s\n", i, length(pdf_files), pdf_name))
    doc_start <- Sys.time()

    response <- call_gemini_api_with_pdf(pdf_path, pdf_name)

    if (is.null(response)) {
      warning(sprintf("Skipping %s - no response from API", pdf_name))
      next
    }

    parsed_data <- parse_gemini_response(response)

    if (!is.null(parsed_data)) {
      results[[pdf_name]] <- parsed_data
      cat("  ✓ Successfully extracted\n")
    } else {
      warning(sprintf("Could not parse data from %s", pdf_name))
    }

    doc_end <- Sys.time()
    cat(sprintf("  ⏱ Time for this document: %s\n\n", format_elapsed(doc_start, doc_end)))

    Sys.sleep(1)
  }

  total_end <- Sys.time()

  write_json(results, output_file, pretty = TRUE)
  cat(sprintf("\n✓ Results saved to %s\n", output_file))
  cat(sprintf("  Processed %d agreements\n", length(results)))
  cat(sprintf("  Total elapsed time: %s\n", format_elapsed(total_start, total_end)))

  results
}

# -----------------------------------------------------------------------------
# RUN THE EXTRACTION
# -----------------------------------------------------------------------------

# Run extraction
extract_debt_agreements("Debt docs", "debt_agreements.json")

# -----------------------------------------------------------------------------
# CONVERT JSON TO DATAFRAME
# -----------------------------------------------------------------------------

# Convert JSON to dataframe
data <- fromJSON("debt_agreements.json")

df <- data |>
  lapply(function(x) {
    # If this is an array of agreements, process each one
    if (
      is.list(x) && !is.null(names(x[[1]])) && "borrower" %in% names(x[[1]])
    ) {
      # This is an array of multiple agreements
      lapply(x, function(agreement) {
        agreement <- normalize_fields(agreement)
        tibble(
          borrower = agreement$borrower %||% NA_character_,
          lender = agreement$lender %||% NA_character_,
          facility_amount = agreement$facility_amount %||% NA_character_,
          currency = agreement$currency %||% NA_character_,
          purpose = agreement$purpose %||% NA_character_,
          interest_structure = agreement$interest_structure %||% NA_character_,
          margin = agreement$margin %||% NA_character_,
          reference_rate = agreement$reference_rate %||% NA_character_,
          interest_payment_dates = agreement$interest_payment_dates %||%
            NA_character_,
          final_maturity_date = agreement$final_maturity_date %||%
            NA_character_,
          repayment_terms = agreement$repayment_terms %||% NA_character_,
          fees = agreement$fees %||% NA_character_,
          security = agreement$security %||% NA_character_,
          personal_guarantor = agreement$personal_guarantor %||% NA_character_,
          agreement_signed_date = agreement$agreement_signed_date %||%
            NA_character_,
          first_disbursement_date = agreement$first_disbursement_date %||%
            NA_character_,
          last_payment_date = agreement$last_payment_date %||% NA_character_,
          source_file = agreement$source_file %||% NA_character_
        )
      }) |>
        bind_rows()
    } else {
      # This is a single agreement object
      x <- normalize_fields(x)
      tibble(
        borrower = x$borrower %||% NA_character_,
        lender = x$lender %||% NA_character_,
        facility_amount = x$facility_amount %||% NA_character_,
        currency = x$currency %||% NA_character_,
        purpose = x$purpose %||% NA_character_,
        interest_structure = x$interest_structure %||% NA_character_,
        margin = x$margin %||% NA_character_,
        reference_rate = x$reference_rate %||% NA_character_,
        interest_payment_dates = x$interest_payment_dates %||% NA_character_,
        final_maturity_date = x$final_maturity_date %||% NA_character_,
        repayment_terms = x$repayment_terms %||% NA_character_,
        fees = x$fees %||% NA_character_,
        security = x$security %||% NA_character_,
        personal_guarantor = x$personal_guarantor %||% NA_character_,
        agreement_signed_date = x$agreement_signed_date %||% NA_character_,
        first_disbursement_date = x$first_disbursement_date %||% NA_character_,
        last_payment_date = x$last_payment_date %||% NA_character_,
        source_file = x$source_file %||% NA_character_
      )
    }
  }) |>
  bind_rows()
