################################################################################
# DEBT AGREEMENT EXTRACTION USING GATEWAY API
# 
# This script extracts structured data from debt agreement PDFs by:
# 1. Converting PDFs to text (native extraction or OCR if needed)
# 2. Sending the text to the Gateway API for structured extraction
# 3. Parsing the JSON response into a clean dataframe
#
# Prerequisites:
# - .Renviron file with: FUND_API_KEY, FUND_CLIENT_ID, FUND_API_URL, FUND_TENANT_ID
# - debtprompt.txt file with extraction guidelines
# - PDFs in a "Debt docs" folder
################################################################################

# Load required libraries
library(AzureAuth)    # For Azure authentication
library(httr2)        # For HTTP requests to the API
library(jsonlite)     # For parsing JSON responses
library(pdftools)     # For PDF text extraction
library(tesseract)    # For OCR (optical character recognition)
library(magick)       # For image preprocessing
library(tidyverse)    # For data manipulation

# ============================================================================
# SETUP: Azure Authentication
# ============================================================================

# Load credentials from user's .Renviron file
readRenviron("C:/Users/atiffin/Documents/.Renviron")

# Get API credentials from environment variables
api_key <- Sys.getenv("FUND_API_KEY")
client_id <- Sys.getenv("FUND_CLIENT_ID")
api_url <- Sys.getenv("FUND_API_URL")
tenant_id <- Sys.getenv("FUND_TENANT_ID")

# Validate that all required credentials are available
if (!nzchar(api_key) || !nzchar(client_id) || !nzchar(api_url) || !nzchar(tenant_id)) {
  stop("Missing required env vars: FUND_API_KEY, FUND_CLIENT_ID, FUND_API_URL, FUND_TENANT_ID")
}

# Authenticate with Azure AD to get an access token
token <- AzureAuth::get_azure_token(
  resource = client_id,
  tenant = tenant_id,
  app = client_id
)

# Extract the actual token string (handles different token object formats)
access_token <- token$credentials$access_token
if (is.null(access_token)) {
  access_token <- token$token
}

# Function to refresh the access token before each API call
get_fresh_token <- function() {
  tryCatch(
    {
      # Attempt to refresh the token
      new_token <- token$refresh()
      new_access <- new_token$credentials$access_token
      if (is.null(new_access)) {
        new_access <- new_token$token
      }
      new_access
    },
    error = function(e) {
      # If refresh fails, re-authenticate
      cat("  ⚠ Token refresh failed, re-authenticating...\n")
      new_token <- AzureAuth::get_azure_token(
        resource = client_id,
        tenant = tenant_id,
        app = client_id
      )
      new_access <- new_token$credentials$access_token
      if (is.null(new_access)) {
        new_access <- new_token$token
      }
      new_access
    }
  )
}

# Load the extraction guidelines from debtprompt.txt
extraction_prompt <- readLines("debtprompt.txt") |>
  paste(collapse = "\n")

# ============================================================================
# PDF TEXT EXTRACTION (with OCR fallback)
# ============================================================================
#
# This function tries multiple strategies to extract text from PDFs:
# 1. Native PDF text extraction (fastest, works for searchable PDFs)
# 2. OCR at 600 DPI (for scanned/image-based PDFs)
# 3. Alternative preprocessing for difficult documents
#
# The function returns whichever method produces the best results.

extract_pdf_text_enhanced <- function(pdf_path) {
  # Step 1: Try native PDF text extraction first
  cat("  Trying native text extraction...\n")
  regular_text <- tryCatch(
    {
      text <- pdf_text(pdf_path) |> paste(collapse = "\n")
      # If we got meaningful content (>100 characters), use it
      if (nchar(str_trim(text)) > 100) {
        cat("  ✓ Successfully extracted text natively\n")
        return(text)
      }
      text
    },
    error = function(e) ""
  )

  # If native extraction didn't work, try OCR
  cat("  Native extraction insufficient, attempting OCR...\n")

  pdf_images <- NULL
  best_result <- regular_text
  best_quality <- nchar(str_trim(regular_text))

  result <- tryCatch(
    {
      # Step 2: Convert PDF pages to high-resolution PNG images (600 DPI)
      cat("  Converting PDF to images at 600 DPI...\n")
      pdf_images <- pdf_convert(pdf_path, dpi = 600, format = "png", antialias = TRUE)

      cat(sprintf("  Processing %d page(s)...\n", length(pdf_images)))
      
      # Process each page through OCR
      ocr_text <- character(length(pdf_images))
      failed_pages <- 0

      for (i in seq_along(pdf_images)) {
        img_path <- pdf_images[i]

        # Skip if image file wasn't created
        if (!file.exists(img_path)) {
          cat(sprintf("  Page %d: File missing, skipping\n", i))
          ocr_text[i] <- ""
          failed_pages <- failed_pages + 1
          next
        }

        # Show progress every 5 pages or on first/last page
        if (i == 1 || i == length(pdf_images) || i %% 5 == 0) {
          cat(sprintf("    Page %d/%d\n", i, length(pdf_images)))
        }

        page_text <- tryCatch(
          {
            # Load the image and prepare it for OCR
            img <- image_read(img_path)
            
            # Step 3a: Primary OCR preprocessing strategy
            # Resize, convert to grayscale, enhance contrast, remove noise, correct skew
            img_processed <- img |>
              image_resize("4000x") |>        # Increase resolution for better recognition
              image_convert(colorspace = "Gray") |>  # Convert to grayscale
              image_normalize() |>            # Stretch contrast to use full range
              image_contrast(sharpen = 1) |>  # Increase contrast
              image_enhance() |>              # Adaptive enhancement
              image_despeckle(times = 2) |>   # Remove noise/speckles
              image_deskew(threshold = 40)    # Correct tilted/skewed pages
            
            # Run OCR with optimized settings
            eng <- tesseract("eng", options = list(
              tessedit_pageseg_mode = "1",           # Auto segmentation with orientation detection
              preserve_interword_spaces = "1"        # Maintain word spacing
            ))
            
            text_a <- ocr(img_processed, engine = eng)
            
            # Step 3b: Try alternative preprocessing if extraction was poor
            # This helps with very faded or low-contrast documents
            if (nchar(str_trim(text_a)) < 50) {
              img_alt <- img |>
                image_resize("4000x") |>
                image_convert(colorspace = "Gray") |>
                image_normalize() |>
                image_white_threshold("50%") |>  # Adaptive thresholding (binary conversion)
                image_morphology("Thinning") |>  # Thin character strokes for recognition
                image_despeckle(times = 2)
              
              text_b <- ocr(img_alt, engine = eng)
              
              # Use whichever method extracted more text
              if (nchar(str_trim(text_b)) > nchar(str_trim(text_a))) {
                text_a <- text_b
              }
            }

            text_a
          },
          error = function(e) {
            cat(sprintf("    Page %d: OCR failed (%s)\n", i, e$message))
            failed_pages <<- failed_pages + 1
            ""
          }
        )

        ocr_text[i] <- page_text
      }

      # Clean up temporary image files to free disk space
      if (!is.null(pdf_images) && length(pdf_images) > 0) {
        existing_files <- pdf_images[file.exists(pdf_images)]
        if (length(existing_files) > 0) {
          suppressWarnings(file.remove(existing_files))
        }
      }

      # Combine all page text into a single document
      combined_text <- paste(ocr_text, collapse = "\n\n")
      combined_quality <- nchar(str_trim(combined_text))

      # Report any issues
      if (failed_pages > length(pdf_images) / 2) {
        cat(sprintf(
          "  ⚠ Warning: %d of %d pages failed OCR\n",
          failed_pages,
          length(pdf_images)
        ))
      } else if (failed_pages > 0) {
        cat(sprintf("  ℹ Note: %d page(s) had OCR issues\n", failed_pages))
      }

      # Use the better result: native extraction or OCR
      if (combined_quality > best_quality) {
        cat(sprintf("  ✓ OCR extracted %d characters\n", combined_quality))
        return(combined_text)
      } else {
        cat("  ✓ Using native extraction result\n")
        return(best_result)
      }
    },
    error = function(e) {
      # Clean up if OCR process failed
      if (!is.null(pdf_images) && length(pdf_images) > 0) {
        existing_files <- pdf_images[file.exists(pdf_images)]
        if (length(existing_files) > 0) {
          suppressWarnings(file.remove(existing_files))
        }
      }

      cat(sprintf(
        "  ✗ OCR process failed: %s\n",
        e$message
      ))
      return(best_result)
    }
  )

  return(result)
}

# ============================================================================
# SEND TEXT TO GATEWAY API FOR EXTRACTION
# ============================================================================
#
# This function sends extracted PDF text to the Gateway API, which uses
# an LLM to identify and extract structured debt agreement data.

call_gateway_api <- function(pdf_path, pdf_name) {
  
  cat("  Extracting text from PDF...\n")
  pdf_text <- extract_pdf_text_enhanced(pdf_path)
  
  # Combine the extraction guidelines with the document content
  full_prompt <- paste(
    extraction_prompt,
    sprintf(
      "Extract debt agreement information from the following document (%s).\n\nIMPORTANT: If this document contains multiple debt agreements, return them as a JSON array. If it contains only one agreement, return a single JSON object.\n\nReturn ONLY valid JSON with these exact field names (use 'Not specified' when data is missing): borrower, lender, facility_amount, currency, purpose, interest_structure, margin, reference_rate, interest_payment_dates, final_maturity_date, repayment_terms, fees, security, personal_guarantor, agreement_signed_date, first_disbursement_date, last_payment_date, source_file.\n\nSet source_file to '%s'.\n\nDocument:\n%s",
      pdf_name,
      pdf_name,
      pdf_text
    ),
    sep = "\n\n"
  )
  
  # Build the API request
  # This follows the OpenAI chat completions format
  payload <- list(
    model = "gpt-5",
    messages = list(
      # System message: tells the API how to behave
      list(
        role = "system",
        content = "You are an expert at extracting structured financial data from debt agreements. You must return ONLY valid JSON with no additional text or formatting."
      ),
      # User message: contains the document and extraction request
      list(
        role = "user",
        content = full_prompt
      )
    ),
    top_p = 1,
    frequency_penalty = 0,
    presence_penalty = 0
  )
  
  # Send the request to the Gateway API
  cat("  Sending to Gateway API...\n")
  
  # Refresh token before API call to avoid 401 errors
  fresh_token <- get_fresh_token()
  
  response <- request(api_url) |>
    req_method("POST") |>
    req_headers(
      "api-key" = api_key,
      "Content-Type" = "application/json",
      "Authorization" = paste("Bearer", fresh_token)
    ) |>
    req_body_json(payload) |>
    req_perform()
  
  # Extract the text content from the API response
  response_json <- resp_body_json(response)
  response_json$choices[[1]]$message$content
}

# ============================================================================
# PARSE API RESPONSE AND NORMALIZE DATA
# ============================================================================

# Parse the JSON response from the API
# Handles cases where the model accidentally wraps JSON in code fences
parse_gateway_response <- function(response_text) {
  if (is.null(response_text)) {
    return(NULL)
  }
  tryCatch(
    {
      # Try to parse the JSON directly
      fromJSON(response_text)
    },
    error = function(e) {
      # If that fails, try removing code fence markers (```json ... ```)
      cleaned <- response_text |>
        str_trim() |>
        str_remove("^```json\\s*") |>
        str_remove("\\s*```$") |>
        str_remove("^```\\s*") |>
        str_remove("\\s*```$")
      
      # Try parsing the cleaned version
      tryCatch(fromJSON(cleaned), error = function(e2) NULL)
    }
  )
}

# Clean up field names and format data for the dataframe
# Converts field names to lowercase and flattens nested lists to text
normalize_fields <- function(x) {
  # Convert all field names to lowercase for consistency
  names(x) <- tolower(names(x))
  
  # Process each field
  x <- lapply(x, function(field) {
    # If a field contains a list (e.g., multiple fees), collapse to semicolon-separated text
    if (is.list(field)) {
      paste(unlist(field), collapse = "; ")
    } else {
      field
    }
  })
  x
}

# ============================================================================
# MAIN EXTRACTION FUNCTION
# ============================================================================
#
# Process all PDFs in a folder and extract debt agreement data

extract_debt_agreements_gateway <- function(
  pdf_directory,
  output_file = "debt_agreements_gateway.json"
) {
  # Get list of all PDF files in the directory
  pdf_files <- list.files(pdf_directory, pattern = "\\.pdf$", full.names = TRUE)

  if (length(pdf_files) == 0) {
    stop(sprintf("No PDF files found in %s", pdf_directory))
  }

  cat(sprintf("\n📋 Starting extraction of %d PDF(s)...\n\n", length(pdf_files)))

  results <- list()

  # Process each PDF file
  for (i in seq_along(pdf_files)) {
    pdf_path <- pdf_files[i]
    pdf_name <- basename(pdf_path)

    cat(sprintf("[%d/%d] Processing: %s\n", i, length(pdf_files), pdf_name))
    start_time <- Sys.time()

    # Extract text and send to API
    response <- call_gateway_api(pdf_path, pdf_name)

    if (is.null(response)) {
      cat("  ✗ No response from API, skipping\n\n")
      next
    }

    # Parse the JSON response
    parsed_data <- parse_gateway_response(response)

    if (!is.null(parsed_data)) {
      # Ensure the source_file field is populated
      if (is.null(parsed_data$source_file)) {
        parsed_data$source_file <- pdf_name
      }

      results[[pdf_name]] <- parsed_data
      cat("  ✓ Successfully extracted\n")
    } else {
      cat("  ✗ Could not parse response as JSON\n")
    }

    elapsed <- difftime(Sys.time(), start_time, units = "secs")
    elapsed_secs <- as.numeric(elapsed)
    hours <- floor(elapsed_secs / 3600)
    minutes <- floor((elapsed_secs %% 3600) / 60)
    seconds <- round(elapsed_secs %% 60, 1)
    
    time_str <- if (hours > 0) {
      sprintf("%dh %dm %.1fs", hours, minutes, seconds)
    } else if (minutes > 0) {
      sprintf("%dm %.1fs", minutes, seconds)
    } else {
      sprintf("%.1fs", seconds)
    }
    
    cat(sprintf("  ⏱ Time for this document: %s\n\n", time_str))

    # Add small delay to avoid overwhelming the API
    Sys.sleep(1)
  }

  # Save results to JSON file
  if (length(results) > 0) {
    write_json(results, output_file, pretty = TRUE, auto_unbox = TRUE)
    cat(sprintf("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"))
    cat(sprintf("✓ Results saved to %s\n", output_file))
    cat(sprintf("  Successfully processed: %d agreement(s)\n", length(results)))
    cat(sprintf("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n\n"))
    return(results)
  } else {
    stop("✗ No data extracted from any PDFs")
  }
}

# ============================================================================
# RUN THE EXTRACTION
# ============================================================================

# Extract all agreements from PDFs
agreements <- extract_debt_agreements_gateway("Debt docs", "debt_agreements_gateway.json")

# ============================================================================
# CONVERT JSON TO DATAFRAME
# ============================================================================
#
# This section loads the JSON results and converts them to a tidy dataframe
# with one row per debt agreement and consistent column names

# Load the extracted JSON data
data <- fromJSON("debt_agreements_gateway.json")

# Convert to dataframe with consistent structure
df <- data |>
  lapply(function(x) {
    # Check if this PDF contains multiple agreements (array) or one agreement (object)
    if (
      is.list(x) && length(x) > 0 && !is.null(names(x[[1]])) && 
      "borrower" %in% tolower(names(x[[1]]))
    ) {
      # Multiple agreements: process each one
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
      # Single agreement: convert directly to row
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

cat(sprintf("\n✓ Loaded %d agreement(s) into dataframe 'df'\n", nrow(df)))
