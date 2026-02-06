# Load required libraries
library(AzureAuth)  # For Azure AD authentication
library(httr2)      # For HTTP requests
library(jsonlite)   # For JSON parsing
library(pdftools)   # For PDF text extraction
library(tesseract)  # For OCR fallback

# Load environment variables from .Renviron file
readRenviron("C:/Users/atiffin/Documents/.Renviron")

# Read configuration from environment variables
api_key <- Sys.getenv("FUND_API_KEY")      # API key for the service
client_id <- Sys.getenv("FUND_CLIENT_ID")  # Azure AD application (client) ID
api_url <- Sys.getenv("FUND_API_URL")      # API endpoint URL
tenant_id <- Sys.getenv("FUND_TENANT_ID")  # Azure AD tenant (directory) ID
scope <- ".default"                         # OAuth scope for token request

# Validate that all required environment variables are set
if (!nzchar(api_key) || !nzchar(client_id) || !nzchar(api_url) || !nzchar(tenant_id)) {
  stop("Missing required env vars: FUND_API_KEY, FUND_CLIENT_ID, FUND_API_URL, FUND_TENANT_ID")
}

# Acquire OAuth2 token from Azure AD interactively
# This matches the msal.PublicClientApplication flow in Python
# Opens a browser window for user authentication if no cached token exists
token <- AzureAuth::get_azure_token(
  resource = client_id,  # Use client ID as the resource identifier
  tenant = tenant_id,    # Tenant where the app is registered
  app = client_id        # Application ID requesting the token
)

# Extract the access token string from the token object
access_token <- token$credentials$access_token
if (is.null(access_token)) {
  access_token <- token$token
}

# Function to ask a question to the LLM and return the response
# Parameters:
#   question - The user's question/prompt as a string
# Returns:
#   The LLM's response content as a string
ask_llm <- function(question) {
  # Build the request payload matching OpenAI chat completions format
  payload <- list(
    model = "gpt-5",                    # Model to use
    messages = list(
      list(
        role = "system",                # System message sets behavior
        content = "You are a helpful assistant."
      ),
      list(
        role = "user",                  # User message contains the question
        content = question
      )
    ),
    top_p = 1,                          # Nucleus sampling parameter
    frequency_penalty = 0,              # Penalize repeated tokens
    presence_penalty = 0                # Penalize new topics
  )
  
  # Make HTTP POST request to the API
  response <- request(api_url) |>
    req_method("POST") |>
    req_headers(
      "api-key" = api_key,              # API key for service authentication
      "Content-Type" = "application/json",
      "Authorization" = paste("Bearer", access_token)  # OAuth2 bearer token
    ) |>
    req_body_json(payload) |>           # Send payload as JSON
    req_perform()                        # Execute the request
  
  # Parse JSON response and extract the message content
  response_json <- resp_body_json(response)
  response_json$choices[[1]]$message$content
}

# Function to ask a question about PDF content using text extraction + OCR
# Parameters:
#   pdf_path - Path to the PDF file
#   prompt - The user's question/prompt as a string
# Returns:
#   The LLM's response content as a string
ask_llm_with_pdf <- function(pdf_path, prompt) {
  # Validate PDF file exists
  if (!file.exists(pdf_path)) {
    stop(paste("PDF file not found:", pdf_path))
  }
  
  # Extract text from PDF
  pdf_text <- pdftools::pdf_text(pdf_path)
  pdf_content <- paste(pdf_text, collapse = "\n")

  # If text extraction fails or is empty, fallback to OCR
  if (!nzchar(trimws(pdf_content))) {
    temp_dir <- tempfile("pdf_ocr_")
    dir.create(temp_dir, recursive = TRUE, showWarnings = FALSE)

    image_paths <- pdftools::pdf_convert(
      pdf_path,
      format = "png",
      dpi = 300,
      filenames = file.path(temp_dir, "page")
    )

    ocr_text <- vapply(
      image_paths,
      function(path) tesseract::ocr(path),
      character(1)
    )
    pdf_content <- paste(ocr_text, collapse = "\n")
  }

  # Build the request payload with PDF text as context
  payload <- list(
    model = "gpt-5",                    # Model to use
    messages = list(
      list(
        role = "system",                # System message sets behavior
        content = "You are a helpful assistant. Answer questions based on the provided document context."
      ),
      list(
        role = "user",                  # User message with context and prompt
        content = paste(
          "Here is the document:\n\n",
          pdf_content,
          "\n\nNow please answer this question:\n\n",
          prompt
        )
      )
    ),
    top_p = 1,                          # Nucleus sampling parameter
    frequency_penalty = 0,              # Penalize repeated tokens
    presence_penalty = 0                # Penalize new topics
  )
  
  # Make HTTP POST request to the API
  response <- request(api_url) |>
    req_method("POST") |>
    req_headers(
      "api-key" = api_key,              # API key for service authentication
      "Content-Type" = "application/json",
      "Authorization" = paste("Bearer", access_token)  # OAuth2 bearer token
    ) |>
    req_body_json(payload) |>           # Send payload as JSON
    req_perform()                        # Execute the request
  
  # Parse JSON response and extract the message content
  response_json <- resp_body_json(response)
  response_json$choices[[1]]$message$content
}

# Example usage
ask_llm("Tell me five interesting things about nowcasting GDP")
ask_llm_with_pdf("PerplexityRun.pdf", "Summarize this document in the catchy style of the Economist Magazine. CRITICAL: The summary must be no more than two sentences")

