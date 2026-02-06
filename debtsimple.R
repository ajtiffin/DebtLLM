library(httr2)
library(jsonlite)
library(pdftools)
library(tidyverse)

# Set your Gemini API key
API_KEY <- Sys.getenv("GEMINI_API_KEY")

if (API_KEY == "") {
  stop("GEMINI_API_KEY environment variable not set.")
}

# Read the extraction prompt
extraction_prompt <- readLines("debtprompt.txt") |>
  paste(collapse = "\n")

# Enhanced text extraction with OCR fallback
extract_pdf_text_enhanced <- function(pdf_path) {
  # Try regular extraction first
  regular_text <- tryCatch(
    {
      pdf_text(pdf_path) |> paste(collapse = "\n")
    },
    error = function(e) ""
  )

  # Use OCR if regular text is sparse
  if (nchar(str_trim(regular_text)) > 100) {
    return(regular_text)
  }

  cat("  Using OCR extraction...\n")

  # Use pdftools OCR function with error suppression
  ocr_text <- tryCatch(
    {
      # Suppress Tesseract warnings about small images
      suppressMessages(suppressWarnings({
        pdf_ocr_text(pdf_path, dpi = 300) |> paste(collapse = "\n\n")
      }))
    },
    error = function(e) {
      cat(sprintf("  OCR failed for %s: %s\n", basename(pdf_path), e$message))
      regular_text
    }
  )

  # Check if OCR produced meaningful text
  if (nchar(str_trim(ocr_text)) < 50) {
    cat(sprintf(
      "  OCR produced limited text for %s, using regular extraction\n",
      basename(pdf_path)
    ))
    return(regular_text)
  }

  return(ocr_text)
}

# Send PDF text to Gemini and get extracted data
call_gemini_api <- function(pdf_text, pdf_name) {
  # Build the request
  request_body <- list(
    contents = list(
      list(
        parts = list(
          list(text = extraction_prompt),
          list(
            text = sprintf(
              "Extract debt agreement information from the following document (%s).\n\nReturn ONLY a valid JSON object with these exact field names (use 'Not specified' when data is missing or when the entire document length is less than 50 characters): borrower, lender, facility_amount, currency, purpose, interest_structure, margin, reference_rate, interest_payment_dates, final_maturity_date, repayment_terms, fees, security, personal_guarantor, agreement_signed_date, first_disbursement_date, last_payment_date, source_file.\n\nSet source_file to '%s'.\n\nDocument:\n%s",
              pdf_name,
              pdf_name,
              pdf_text
            )
          )
        )
      )
    )
  )

  tryCatch(
    {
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

# Parse JSON text into an R object
parse_gemini_response <- function(response_text) {
  if (is.null(response_text)) {
    return(NULL)
  }

  tryCatch(
    {
      # Remove markdown code block wrapping if present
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

  # Convert any list fields to character strings, and ensure all scalars are character too
  x <- lapply(x, function(field) {
    if (is.list(field)) {
      paste(unlist(field), collapse = "; ")
    } else {
      as.character(field)
    }
  })

  x
}

# Process all PDFs in a folder
extract_debt_agreements <- function(
  pdf_directory,
  output_file = "debt_agreements.json"
) {
  # Get list of PDFs
  pdf_files <- list.files(pdf_directory, pattern = "\\.pdf$", full.names = TRUE)

  if (length(pdf_files) == 0) {
    stop(sprintf("No PDF files found in %s", pdf_directory))
  }

  results <- list()

  # Process each PDF
  for (i in seq_along(pdf_files)) {
    pdf_path <- pdf_files[i]
    pdf_name <- basename(pdf_path)

    cat(sprintf("[%d/%d] Processing: %s\n", i, length(pdf_files), pdf_name))

    # Extract text and send to Gemini
    pdf_text <- extract_pdf_text_enhanced(pdf_path)
    response <- call_gemini_api(pdf_text, pdf_name)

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

    Sys.sleep(1)
  }

  # Save results to JSON file
  write_json(results, output_file, pretty = TRUE)
  cat(sprintf("\n✓ Results saved to %s\n", output_file))
  cat(sprintf("  Processed %d agreements\n", length(results)))

  results
}

# Run extraction
extract_debt_agreements("Debt docs", "debt_agreements.json")

# Convert JSON to dataframe - handle both single objects and arrays
data <- fromJSON("debt_agreements.json", simplifyVector = FALSE)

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
