library(httr2)
library(jsonlite)
library(pdftools)
library(tesseract) # ADD THIS
library(magick) # ADD THIS
library(tidyverse)
# first set ollama serve in CLI
OLLAMA_HOST <- Sys.getenv("OLLAMA_HOST", unset = "http://localhost:11434")

resp <- httr2::request(paste0(OLLAMA_HOST, "/api/tags")) |>
  httr2::req_perform()

resp_body_json(resp)$models
# Ollama setup (override with Sys.setenv(OLLAMA_HOST="http://localhost:11434", OLLAMA_MODEL="llama3.1"))
OLLAMA_MODEL <- Sys.getenv(
  "OLLAMA_MODEL",
  # unset = "llama3.1:8b-instruct-q4_K_M"
  unset = "qwen2.5:7b"
)

# Read the extraction prompt (guidelines live in debtprompt.txt)
extraction_prompt <- readLines("debtprompt.txt") |>
  paste(collapse = "\n")

# Enhanced OCR extraction with preprocessing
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

  cat("  Using enhanced OCR...\n")

  pdf_images <- NULL

  result <- tryCatch(
    {
      # Convert with higher DPI for better quality
      pdf_images <- pdf_convert(pdf_path, dpi = 400, format = "png")

      # Process each image
      ocr_text <- character(length(pdf_images))
      failed_pages <- 0

      for (i in seq_along(pdf_images)) {
        img_path <- pdf_images[i]

        # Check if file exists before processing
        if (!file.exists(img_path)) {
          cat(sprintf("  Page %d file missing, skipping...\n", i))
          ocr_text[i] <- ""
          failed_pages <- failed_pages + 1
          next
        }

        cat(sprintf("  Converting page %d to %s...", i, basename(img_path)))

        page_text <- tryCatch(
          {
            result_text <- image_read(img_path) |>
              image_resize("3000x") |>
              image_normalize() |>
              image_enhance() |>
              image_sharpen(radius = 1) |>
              ocr(engine = tesseract("eng"))

            cat(" done!\n")
            result_text
          },
          error = function(e) {
            cat(" failed!\n")
            failed_pages <<- failed_pages + 1
            ""
          }
        )

        ocr_text[i] <- page_text
      }

      # Clean up files immediately after processing
      if (!is.null(pdf_images) && length(pdf_images) > 0) {
        existing_files <- pdf_images[file.exists(pdf_images)]
        if (length(existing_files) > 0) {
          file.remove(existing_files)
        }
      }

      # Check if too many pages failed
      if (failed_pages > length(pdf_images) / 2) {
        cat(sprintf(
          "  Enhanced OCR failed for %s: %d of %d pages failed\n",
          basename(pdf_path),
          failed_pages,
          length(pdf_images)
        ))
        return(regular_text)
      }

      paste(ocr_text, collapse = "\n\n")
    },
    error = function(e) {
      # Cleanup files on error
      if (!is.null(pdf_images) && length(pdf_images) > 0) {
        existing_files <- pdf_images[file.exists(pdf_images)]
        if (length(existing_files) > 0) {
          file.remove(existing_files)
        }
      }

      cat(sprintf(
        "  Enhanced OCR failed for %s: %s\n",
        basename(pdf_path),
        e$message
      ))
      return(regular_text)
    }
  )

  return(result)
}

# Call local Ollama /api/generate with format="json" and stream=FALSE
call_ollama_api <- function(pdf_text, pdf_name) {
  # Compose a single prompt that includes the system instructions and the document
  full_prompt <- paste(
    extraction_prompt,
    sprintf(
      "Extract debt agreement information from the following document (%s).\n\nReturn ONLY a valid JSON object with these exact field names (use 'Not specified' when data is missing or when the entire document length is less than 50 characters): borrower, lender, facility_amount, currency, purpose, interest_structure, margin, reference_rate, interest_payment_dates, final_maturity_date, repayment_terms, fees, security, personal_guarantor, agreement_signed_date, first_disbursement_date, last_payment_date, source_file.\n\nSet source_file to '%s'.\n\nDocument:\n%s",
      pdf_name,
      pdf_name,
      pdf_text
    ),
    sep = "\n\n"
  )

  req <- request(paste0(OLLAMA_HOST, "/api/generate")) |>
    req_method("POST") |>
    req_headers("Content-Type" = "application/json") |>
    req_body_json(list(
      model = OLLAMA_MODEL,
      prompt = full_prompt,
      format = "json", # ask Ollama to return valid JSON
      stream = FALSE
    ))

  resp <- req_perform(req)
  rb <- resp_body_json(resp)

  # Ollama returns an object with a 'response' field containing the model text
  rb$response
}

# Parse JSON text into an R object
parse_ollama_response <- function(response_text) {
  if (is.null(response_text)) {
    return(NULL)
  }
  tryCatch(
    {
      fromJSON(response_text)
    },
    error = function(e) {
      # Fallback: try to strip code fences if a model adds them
      cleaned <- response_text |>
        str_trim() |>
        str_remove("^```json\\s*") |>
        str_remove("\\s*```$") |>
        str_remove("^```\\s*") |>
        str_remove("\\s*```$")
      tryCatch(fromJSON(cleaned), error = function(e2) NULL)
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
      field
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

    # Extract text and send to Ollama
    pdf_text <- extract_pdf_text_enhanced(pdf_path)
    response <- call_ollama_api(pdf_text, pdf_name)

    if (is.null(response)) {
      warning(sprintf("Skipping %s - no response from Ollama", pdf_name))
      next
    }

    parsed_data <- parse_ollama_response(response)

    if (!is.null(parsed_data)) {
      # Ensure source_file is present
      if (is.null(parsed_data$source_file)) {
        parsed_data$source_file <- pdf_name
      }

      results[[pdf_name]] <- parsed_data
      cat("  ✓ Successfully extracted\n")
    } else {
      warning(sprintf("Could not parse data from %s", pdf_name))
    }

    # Add small delay between requests
    Sys.sleep(1)
  }

  # Save results to JSON file
  if (length(results) > 0) {
    write_json(results, output_file, pretty = TRUE, auto_unbox = TRUE)
    cat(sprintf("\n✓ Results saved to %s\n", output_file))
    cat(sprintf("  Processed %d agreements\n", length(results)))
    return(results)
  } else {
    stop("No data extracted from any PDFs")
  }
}

# Run extraction
agreements <- extract_debt_agreements("Debt docs", "debt_agreements.json")

# Convert JSON to dataframe
data <- fromJSON("debt_agreements.json")

df <- data |>
  lapply(function(x) {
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
  }) |>
  bind_rows()
