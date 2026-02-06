library(ellmer)
library(jsonlite)
library(pdftools)
library(tidyverse)

# Read the extraction prompt
extraction_prompt <- readLines("debtprompt.txt") |>
  paste(collapse = "\n")

# Extract text from a single PDF
extract_pdf_text <- function(pdf_path) {
  pdf_text(pdf_path) |>
    paste(collapse = "\n")
}

# Send PDF text to Gemini and get extracted data
call_gemini_api <- function(pdf_text, pdf_name) {
  # Create a chat with Gemini
  chat <- chat_google_gemini(
    system = extraction_prompt
  )

  # Send the PDF text and get response
  prompt_text <- sprintf(
    "Extract debt agreement information from: %s\n\n%s\n\nReturn ONLY valid JSON with fields: borrower, lender, facility_amount, currency, purpose, interest_structure, margin, reference_rate, interest_payment_dates, final_maturity_date, repayment_terms, fees, security, personal_guarantor, agreement_signed_date, first_disbursement_date, last_payment_date, source_file",
    pdf_name,
    pdf_text
  )

  chat$chat(prompt_text)
}

# Parse JSON text into an R object
parse_gemini_response <- function(response_text) {
  # Remove markdown code block wrapping if present
  cleaned_text <- response_text |>
    str_trim() |>
    str_remove("^```json\\s*") |>
    str_remove("\\s*```$")

  fromJSON(cleaned_text)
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
    pdf_text <- extract_pdf_text(pdf_path)
    response <- call_gemini_api(pdf_text, pdf_name)
    parsed_data <- parse_gemini_response(response)

    # Store the result
    results[[pdf_name]] <- parsed_data
    cat("  ✓ Successfully extracted\n")

    # Wait before next API call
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

# Convert JSON to dataframe
data <- fromJSON("debt_agreements.json")

df <- data |>
  lapply(function(x) {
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
  }) |>
  bind_rows()
