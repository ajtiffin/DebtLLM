library(httr2)
library(jsonlite)
library(pdftools)
library(tidyverse)

# Set your Gemini API key
API_KEY <- Sys.getenv("GEMINI_API_KEY")

if (API_KEY == "") {
  stop(
    "GEMINI_API_KEY environment variable not set. Please set it before running this script."
  )
}

# Read the extraction prompt
extraction_prompt <- readLines("debtprompt.txt") |>
  paste(collapse = "\n")

# Function to extract text from PDF
extract_pdf_text <- function(pdf_path) {
  tryCatch(
    {
      pdf_text(pdf_path) |>
        paste(collapse = "\n")
    },
    error = function(e) {
      warning(sprintf("Unable to process PDF: %s", pdf_path))
      NA_character_
    }
  )
}

# Function to call Gemini API
call_gemini_api <- function(pdf_text, pdf_name) {
  request_body <- list(
    contents = list(
      list(
        parts = list(
          list(text = extraction_prompt),
          list(
            text = sprintf(
              "Extract debt agreement information from the following document (%s):\n\n%s\n\nReturn ONLY a valid JSON object with these exact field names (use null for missing data): borrower, lender, facility_amount, currency, purpose, interest_structure, margin, reference_rate, interest_payment_dates, final_maturity_date, repayment_terms, fees, security, personal_guarantor, agreement_signed_date, first_disbursement_date, last_payment_date, source_file",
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
        "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent"
      ) |>
        req_headers("Content-Type" = "application/json") |>
        req_url_query(key = API_KEY) |>
        req_body_json(request_body) |>
        req_perform()

      resp_content <- resp_body_json(response)

      # Extract text from response
      if (
        !is.null(resp_content$candidates) && length(resp_content$candidates) > 0
      ) {
        if (!is.null(resp_content$candidates[[1]]$content$parts[[1]]$text)) {
          return(resp_content$candidates[[1]]$content$parts[[1]]$text)
        }
      }
      return(NULL)
    },
    error = function(e) {
      warning(sprintf("API error for %s: %s", pdf_name, e$message))
      NULL
    }
  )
}

# Function to parse JSON response - UPDATED
parse_gemini_response <- function(response_text) {
  tryCatch(
    {
      # First, try parsing the entire response as JSON
      parsed <- fromJSON(response_text)
      return(parsed)
    },
    error = function(e) {
      # If that fails, try extracting JSON from the text
      tryCatch(
        {
          # Use a more robust regex to find JSON objects
          json_match <- gregexpr(
            "\\{[^{}]*(?:\\{[^{}]*\\}[^{}]*)*\\}",
            response_text,
            perl = TRUE
          )
          if (json_match[[1]][1] != -1) {
            json_str <- substr(
              response_text,
              json_match[[1]][1],
              json_match[[1]][1] + attr(json_match[[1]], "match.length")[1] - 1
            )
            fromJSON(json_str)
          } else {
            # Print the response for debugging
            cat("DEBUG: Response text:\n")
            cat(response_text)
            cat("\n---END DEBUG---\n")
            NULL
          }
        },
        error = function(e2) {
          warning(sprintf("Could not parse Gemini response: %s", e2$message))
          NULL
        }
      )
    }
  )
}

# Main extraction function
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

  for (i in seq_along(pdf_files)) {
    pdf_path <- pdf_files[i]
    pdf_name <- basename(pdf_path)

    cat(sprintf("[%d/%d] Processing: %s\n", i, length(pdf_files), pdf_name))

    # Extract text from PDF
    pdf_text <- extract_pdf_text(pdf_path)

    if (is.na(pdf_text)) {
      next
    }

    # Call Gemini API
    cat("  Calling Gemini API...\n")
    response <- call_gemini_api(pdf_text, pdf_name)

    if (is.null(response)) {
      warning(sprintf("No response from Gemini for %s", pdf_name))
      next
    }

    # Parse response
    parsed_data <- parse_gemini_response(response)

    if (!is.null(parsed_data)) {
      results[[pdf_name]] <- parsed_data
      cat("  ✓ Successfully extracted\n")
    } else {
      warning(sprintf("Could not parse data from %s", pdf_name))
    }

    # Add small delay to respect API rate limits
    Sys.sleep(1)
  }

  # Write results to JSON file
  if (length(results) > 0) {
    write_json(results, output_file, pretty = TRUE)
    cat(sprintf("\n✓ Results saved to %s\n", output_file))
    cat(sprintf("  Processed %d agreements\n", length(results)))
    return(results)
  } else {
    stop("No data extracted from any PDFs")
  }
}

# Usage example:
extract_debt_agreements("Debt docs", "debt_agreements.json")

# To convert JSON to dataframe later:
# library(jsonlite)
# data <- fromJSON("debt_agreements.json")
# df <- bind_rows(lapply(data, as.data.frame))
