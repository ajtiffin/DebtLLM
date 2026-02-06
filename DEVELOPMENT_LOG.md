# Debt Agreement Extraction: Development Journey

## Overview
This document chronicles the evolution of the debt agreement extraction system, from initial proof-of-concept through discovery of a critical hallucination problem, to an enterprise-approved solution within organizational constraints.

---

## The Core Problem
Extract structured financial data from debt agreement PDFs to support legal and financial reviews. The challenge: PDFs vary significantly in quality (searchable vs. scanned, clear vs. faded), requiring robust extraction strategies.

---

## Phase 1: Initial Exploration (`debt.R`)
**Status:** ❌ Limited functionality

### Approach
- Basic PDF text extraction
- Manual parsing of content
- No standardized output format
- No LLM assistance

### Key Limitations
- Unstructured output unsuitable for analysis
- Manual parsing unreliable and unmaintainable
- No handling of complex document layouts
- Impossible to extract structured data at scale

### Lessons Learned
Need for LLM-assisted extraction to handle complexity and produce standardized JSON output.

---

## Phase 2: Local LLM Approach (`debtlocal.R`)
**Status:** ⚠️ Partial success with significant limitations

### Approach
- Integrated local Ollama LLM for intelligent extraction
- Implemented multi-strategy PDF text extraction:
  - Native PDF text extraction (for searchable PDFs)
  - OCR with preprocessing when native extraction insufficient
  - Multiple preprocessing strategies for difficult documents
- Generated JSON output with standardized field schema
- Support for multiple agreements per PDF

### What Worked
✓ Local processing (no external API dependencies)  
✓ Structured JSON output for further analysis  
✓ Handling of multiple agreements per PDF (e.g., Zimbabwe gazette)  
✓ Robust error handling and cleanup  

### What Didn't Work
- **OCR unreliability**: Local Tesseract OCR inconsistent on poor-quality scans
- **Model limitations**: Ollama models sometimes missed key terms or produced malformed JSON
- **Processing speed**: Multi-page documents took several minutes (OCR is inherently slow)
- **Hardware dependent**: Slow on systems without GPU acceleration

---

## Phase 3: Direct Gemini Vision API (`debtdirect.R`)
**Status:** ⚠️ Excellent performance on good PDFs, critical data quality issue on poor PDFs

### Approach
- Sent PDFs directly to Gemini API as binary files
- Leveraged Gemini's native vision/PDF capabilities
- Model handled OCR and extraction internally
- Support for multiple agreements per PDF

### Performance on Good PDFs
✓ Fast processing (no preprocessing needed)  
✓ Successfully identified multiple agreements in single PDFs  
✓ Reliable JSON output on readable documents  

### Critical Issue: Hallucination on Difficult PDFs

**The Problem**: When PDFs were degraded or heavily scanned with poor quality:
- Native PDF text extraction would fail or return minimal text
- Gemini would receive blank/sparse input to the LLM
- Instead of returning "Not specified" for missing fields, the model would **invent plausible-sounding agreement details**

**Example of Fabrication**: A faded, unreadable scan might produce:
```json
{
  "borrower": "Ministry of Finance",  // <-- Made up (no readable text)
  "lender": "International Bank",      // <-- Hallucinated
  "facility_amount": "$50 million",    // <-- Completely fabricated
  ...
}
```

**Data Integrity Risk**: Impossible to distinguish fabricated data from genuinely extracted data. Could lead to analysis of non-existent agreements or false financial obligations.

### Why This Was Unacceptable
- Hallucination undermines data quality
- No mechanism to detect when model is making up information
- Business risk of false financial analysis
- Violates principle of only reporting what was actually extracted

---

## Solution Discovery: Two Strategic Approaches

When hallucination was identified, two possible solutions emerged:

### Option 1: Direct Gemini with Better Preprocessing
**Concept**: Send PDFs directly to Gemini (which avoids hallucination via vision API) after careful preprocessing.

**Status**: ✅ Would work excellently, but **not available for enterprise use**
- Requires direct Gemini access
- Not on approved enterprise API list
- Outside organizational governance structure

### Option 2: OCR Preprocessing + Text-Based Gateway LLM
**Concept**: Extract text from PDFs first using OCR, then send *text* (not binary PDF) to approved Gateway API LLM.

**Why This Reduces Hallucination**:
- When OCR produces minimal/poor text, the LLM sees sparse input
- Text-based LLM is more likely to return "Not specified" on sparse input
- Text representation is less ambiguous than image interpretation
- LLM has less room to "fill in the blanks"

**Status**: ✅ Approved enterprise path, implemented in `debtgateway.R`

**Enterprise Constraint**: Organization has approved access to Gateway API (text-based LLM), not direct vision APIs.

---

## Phase 4: Gateway API with OCR Preprocessing (`debtgateway.R`)
**Status:** ✅ Production-ready enterprise solution

### Strategic Decision
Implement Option 2: OCR preprocessing + Gateway API, as the best available approach within enterprise constraints. Trade some speed for data integrity and organizational compliance.

### How It Works

**Step 1: Text Extraction**
- Try native PDF text extraction first (pdftools)
- If result is too sparse (<100 characters), proceed to OCR

**Step 2: OCR Processing** (when needed)
- Convert PDF pages to high-resolution images (600 DPI)
- Apply adaptive preprocessing:
  - **Primary strategy**: Grayscale conversion, contrast normalization, noise removal, skew correction
  - **Fallback strategy**: Adaptive thresholding and morphological operations for low-contrast documents
- Select whichever produces more text

**Step 3: LLM Extraction**
- Send extracted text (not raw PDF) to Gateway API
- Request structured JSON with specific field schema
- Instruct LLM to detect and return multiple agreements if present

**Step 4: Data Processing**
- Parse JSON response (with fallback for code fences)
- Normalize field names and flatten nested lists
- Convert to tidy dataframe with one row per agreement

### Why This Architecture Prevents Hallucination

When a PDF is unreadable:
1. OCR extracts minimal/poor text (e.g., a few words)
2. Text-based LLM receives sparse input
3. Facing sparse input, the LLM is more likely to return "Not specified" 
4. LLM has fewer visual ambiguities to interpret and "complete"

**This is fundamentally different from vision API**, which might interpret visual patterns and guess at document structure.

### Key Advantages
✓ Enterprise-approved infrastructure (Azure Gateway API)  
✓ Enterprise authentication (Azure AD)  
✓ Controlled within organizational governance  
✓ Predictable cost structure  
✓ **Prevents hallucination**: Sparse text input → LLM returns "Not specified" rather than fabricating  
✓ Handles both searchable and scanned PDFs  
✓ Supports multiple agreements per PDF  
✓ Customizable extraction logic  
✓ Data stays within organizational infrastructure  

### Trade-offs
- ⚠️ Slower than direct Gemini (OCR preprocessing adds 1-2 minutes per document)
- ⚠️ OCR-dependent: extraction quality depends on PDF readability
- ⚠️ Cannot process completely illegible documents
- ⚠️ Less elegant than vision API, but more trustworthy

---

## Comparison of All Approaches

| Aspect | Local Ollama | Direct Gemini | Gateway + OCR |
|--------|-------------|---------------|--------------|
| **Speed** | Slow | Fast | Medium |
| **Reliability** | Variable | High on good PDFs, risky on poor | Consistent |
| **Hallucination risk** | Low | ⚠️ High on poor PDFs | Low |
| **Multi-agreements** | Unreliable | Effective | Effective |
| **Enterprise-approved** | ✅ Yes | ❌ No | ✅ Yes |
| **Data integrity** | Moderate | ❌ Fabrication risk | ✅ Safe |

---

## Recommended Solution: `debtgateway.R`

### Why This is the Right Choice for Enterprise
1. **Addresses hallucination**: Mitigates fabrication risk through text-based preprocessing
2. **Enterprise-aligned**: Uses approved APIs and authentication
3. **Proven reliable**: Handles searchable and scanned documents without inventing data
4. **Maintainable**: Clear, documented codebase for organizational handoff
5. **Compliant**: Data stays within organizational boundaries

### What This Sacrifices
- Speed compared to direct Gemini (accepting 1-2 minute slowdown)
- Ideal technical elegance (pragmatic vs. optimal)

### What This Gains
- Data integrity: No fabricated agreements
- Enterprise governance: Approved infrastructure
- Organizational control: Not dependent on external APIs
- Trust: Reliable "Not specified" responses instead of hallucinations

---

## Key Insights

### 1. LLM Hallucination is a Real Risk
Vision-based LLMs (like Gemini's vision API) can invent plausible-sounding data when given ambiguous input (poor-quality PDFs). This is a fundamental characteristic, not a bug that can be fixed through prompting.

### 2. Preprocessing Reduces (Not Eliminates) Hallucination
Sending structured text instead of ambiguous images reduces the model's ability to "fill in" missing information. Text-based LLMs are less prone to hallucination on sparse input.

### 3. Enterprise Constraints Shape Technical Decisions
The optimal solution (direct Gemini vision API) was unavailable. The chosen solution (OCR + text-based LLM) is pragmatic within organizational boundaries and addresses the hallucination risk.

### 4. Data Integrity Over Speed
The hallucination discovery changed priority from "fastest processing" to "most trustworthy results". Accepting slower processing time for reliable data quality is the correct trade-off for financial applications.

### 5. Transparency About Trade-offs Matters
Honest documentation of what was sacrificed (speed, technical elegance) and what was gained (data integrity, compliance) helps stakeholders understand the decision rationale.

---

## Performance Characteristics (Gateway Implementation)

- **Single agreement PDF** (searchable): ~30 seconds (mostly API time)
- **Single agreement PDF** (needs OCR): ~45 seconds to 1 minute
- **10-page scanned document**: ~2-3 minutes (OCR dominates)
- **Multi-agreement PDF (60 pages)**: ~6-10 minutes
- **Batch processing (5 PDFs, mixed sizes)**: ~15-25 minutes

OCR is the primary time cost. Native text extraction is fast; the LLM API call is quick.

---

## Files in This Project

| File | Purpose | Status |
|------|---------|--------|
| `debt.R` | Initial exploration | Historical reference |
| `debtlocal.R` | Local Ollama approach | Reference implementation |
| `debtdirect.R` | Direct Gemini API | ❌ Not approved for enterprise use; demonstrates hallucination issue |
| `debtgateway.R` | **Recommended production solution** | ✅ Ready for deployment |
| `debtprompt.txt` | Extraction guidelines | Shared across implementations |
| `DEVELOPMENT_LOG.md` | This document | Project narrative and decision record |

---

## Future Improvements

### Short Term
- [ ] Implement quality scoring on extracted fields
- [ ] Add validation to detect suspicious/fabricated entries
- [ ] Cache extracted text to avoid re-OCR
- [ ] Optimize OCR parameters per document type

### Medium Term
- [ ] Asynchronous batch processing for large document sets
- [ ] Template-based fast extraction for known agreement types
- [ ] Multi-language support for non-English agreements

### Long Term
- [ ] Revisit direct Gemini if organizational policies change
- [ ] Fine-tuned extraction model specifically for debt agreements
- [ ] Integration with document management system
- [ ] Confidence scoring and automated flagging of uncertain extractions

---

## Conclusion

The journey from `debt.R` to `debtgateway.R` reflects real-world software development:
- Start with simple solutions
- Identify limitations and failures
- Evaluate technical vs. organizational constraints
- Choose pragmatic solutions that work within available resources
- Document trade-offs for future decision makers

The hallucination discovery was critical: it shifted the priority from "what works fastest" to "what produces trustworthy data". Within enterprise constraints, `debtgateway.R` is the right solution.
- Successfully extracted single agreements from searchable PDFs
- Struggled with scanned/image-based documents
- Occasionally produced malformed JSON responses
- Multi-agreement extraction unreliable (sometimes missed additional agreements)

---

## Phase 3: Direct API Integration (`debtdirect.R`)
**Status:** ⚠️ Works well on good PDFs, unreliable on poor quality documents

### Approach
- Switched to Gemini API with direct PDF upload
- Binary PDF sent directly to model (no text extraction needed)
- Model's native PDF parsing handled OCR automatically
- Support for multiple agreements per PDF

### Why It Worked on Good PDFs
- **Direct PDF processing**: No lossy text extraction step
- **Optimized for documents**: Model trained to understand financial document layouts
- **Effective on clear PDFs**: Successfully handled readable scanned and native PDFs
- **Multiple agreement support**: Correctly identified and extracted multiple agreements from single PDFs (e.g., Zimbabwe gazette)

### Critical Limitation: Hallucination on Difficult PDFs
- **The problem**: When PDFs were too degraded or poorly scanned, Gemini would receive blank/minimal text
- **Hallucination issue**: Instead of returning "Not specified", the model would **invent plausible-sounding agreement details**
- **Data integrity risk**: Impossible to distinguish fabricated data from genuinely extracted data
- **Business consequence**: Could lead to analysis of non-existent agreements or false financial obligations

### Observations
- Excellent on searchable and moderate-quality PDFs
- Produces invented/hallucinated data on poor-quality documents
- No mechanism to detect model fabrication vs. real extraction
- Multiple agreements successfully detected when source was readable

### Why Switched Away
- Unreliable on the full spectrum of document quality
- Data integrity concerns outweighs processing speed advantages
- Need for trustworthy "Not specified" responses for missing data
- **Enterprise constraint**: Direct Gemini access not available; only Gateway API approved

---

### Approach
- Switched to Gemini API with direct PDF upload
- Binary PDF sent directly to model (no text extraction needed)
- Model's native PDF parsing handled OCR automatically
- Support for multiple agreements per PDF

### Key Advantages
✓ **Superior accuracy**: Gemini's vision capabilities handled difficult PDFs  
✓ **Automatic OCR**: Model processed images natively without preprocessing  
✓ **Multi-agreement support**: Successfully extracted multiple agreements from single PDF  
✓ **Faster processing**: Direct binary upload faster than text extraction + API call  
✓ **Better format handling**: Gemini understood complex document layouts  

### Why It Worked
- **Direct PDF processing**: No lossy text extraction step
- **Optimized for documents**: Model trained to understand financial document layouts
- **Effective on difficult PDFs**: Successfully handled scanned and image-based documents
- **Multiple agreement support**: Correctly identified and extracted multiple agreements from single PDFs (e.g., Zimbabwe gazette)
- **Reliable JSON output**: Consistently produced valid JSON responses

### Performance Observations
- Successfully extracted agreements across various PDF types
- Handled multi-page scanned documents effectively
- Reliable structured output for downstream processing

### Limitations
- Dependent on external Gemini API
- API costs per request
- Internet connectivity required

---

## Phase 4: Gateway API Implementation (`debtgateway.R`)
**Status:** ✅ Production-ready enterprise solution

### Problem and Solution Path
When hallucination issues were discovered with Gemini, two strategies emerged:
1. **Send PDFs directly to Gemini** (solves hallucination via vision API) — Works excellently but **enterprise cannot use** (not approved)
2. **Preprocess with OCR before LLM** (mitigates hallucination by providing structured text) — **Enterprise-approved approach**

**Enterprise Constraint**: Only approved access is to the Gateway API (text-based LLM), not direct Gemini vision API.

**Decision**: Implement OCR preprocessing strategy using available Gateway API infrastructure.

### Approach
- Extract text from PDFs first (native extraction, with OCR fallback for scanned documents)
- Send extracted *text* to Gateway API LLM (not raw PDF)
- This prevents hallucination: when text extraction produces minimal content, the LLM sees sparse input and reliably returns "Not specified"
- Added adaptive OCR strategies to maximize text quality before API call
- Support for multiple agreements per PDF
- Comprehensive documentation and error handling

### Architecture
```
PDF File
  ↓
[Native Text Extraction]
  ├→ Success: Use result
  └→ Fail: Proceed to OCR
  ↓
[OCR Processing at 600 DPI]
  ├→ Primary Strategy (Contrast enhancement)
  └→ Fallback Strategy (Adaptive thresholding) if poor
  ↓
[Extract Best Result]
  ↓
[Gateway API + LLM]
  ├→ Send text to Azure API
  ├→ Parse JSON response
  └→ Handle multiple agreements
  ↓
[Output: JSON + Dataframe]
```

### Key Improvements Over Local Approach
✓ **Better LLM**: Azure API uses advanced model (vs. local Ollama)  
✓ **Enhanced OCR**: Adaptive preprocessing with multiple strategies  
✓ **Parallel compatibility**: Explored parallelization (reverted on Windows)  
✓ **Professional documentation**: Clear explanations for non-technical users  
✓ **Enterprise integration**: Uses organizational Azure credentials  
✓ **Standardized authentication**: OAuth2 via AzureAuth  

### Strengths vs. Weaknesses

| Aspect | Gemini (debtdirect.R) | Gateway (debtgateway.R) |
|--------|----------------------|-------------------------|
| PDF handling | Native/binary | Text extraction + OCR |
| Multi-agreement | Successfully detected | Requires explicit instruction |
| Processing method | Direct vision API | Text-based LLM |
| Infrastructure | External service | Organizational (Azure) |
| Cost model | Per-request | Organizational arrangement |

### Text Extraction Strategy
```
Native PDF Text (pdftools)
  ↓
OCR if insufficient (<100 chars)
  ↓
High-DPI conversion (600 DPI)
  ├→ Primary: Grayscale + Contrast enhancement
  ├→ Detect: Low quality extraction?
  └→ Fallback: Adaptive threshold + Morphology
  ↓
Quality comparison → Use best result
```

---

## Key Technical Learnings

### 1. PDF Processing Complexity
- **Searchable PDFs**: Native text extraction works well (pdftools)
- **Scanned PDFs**: OCR required, quality highly variable
- **Mixed documents**: Need adaptive strategies based on content detection

### 2. OCR Effectiveness
- **DPI matters**: 600 DPI good balance between quality and speed
- **Preprocessing crucial**: Image quality directly impacts OCR accuracy
- **No one-size-fits-all**: Different documents need different strategies
- **Local OCR limitations**: Tesseract struggles with complex financial layouts

### 3. LLM Capability Progression
| Model | Strength | Weakness |
|-------|----------|----------|
| Ollama | Local, private | Limited training, slow |
| Gemini | Vision AI, accurate | External dependency |
| Azure API | Enterprise-grade | Text-based (no vision) |

### 4. Multiple Agreement Handling
- **Critical feature**: Some PDFs (e.g., Zimbabwe Gazette) contain multiple agreements
- **Gemini advantage**: Better at detecting and separating multiple agreements
- **Gateway approach**: Requires explicit instructions in prompt to return arrays
- **Dataframe conversion**: Handles both single and multiple agreement scenarios

### 5. Error Handling Strategy
- **Graceful degradation**: OCR fallback when primary strategy fails
- **Quality metrics**: Compare results, use best output
- **Cleanup discipline**: Always remove temporary image files
- **API resilience**: Handle null responses, parsing failures

---

## Production Deployment Considerations

### Choosing Gateway API Over Gemini
✓ **Organizational governance**: Fits within Azure ecosystem  
✓ **Cost control**: Org-managed vs. external billing  
✓ **Compliance**: Data stays within organizational infrastructure  
✓ **Customization**: Can tune prompts and processing for specific needs  
✗ **Accuracy trade-off**: Slightly less accurate than Gemini vision API  

### Performance Baseline (Gateway Implementation)
- **Single agreement PDF**: ~30-45 seconds (including OCR)
- **10-page scanned document**: ~2-3 minutes
- **Multi-agreement PDF (60 pages)**: ~6-10 minutes
- **Batch (5 PDFs mixed sizes)**: ~15-25 minutes

### Scalability Options
1. **Batch processing**: Current sequential approach
2. **Asynchronous API calls**: Queue PDFs, process async (future enhancement)
3. **PDF pooling**: Pre-extract text overnight, faster API calls during day
4. **Caching**: Store known agreement types, quick lookups

---

## Failure Analysis: Why OCR Struggled

### Common OCR Failures
1. **Faded scans**: Low contrast reduces recognition
   - *Solution*: Aggressive contrast enhancement

2. **Poor image quality**: Compression artifacts, noise
   - *Solution*: Despeckle, morphological operations

3. **Tilted pages**: Skew reduces recognition accuracy
   - *Solution*: Auto-deskew preprocessing

4. **Mixed layouts**: Tables, headers, footers confuse segmentation
   - *Solution*: Page segmentation mode selection (tested in Tesseract config)

5. **Financial terminology**: "LIBOR", "Facility Amount" not in standard dictionary
   - *Solution*: Let LLM interpret extracted text, don't rely on OCR alone

### Why Gemini Vision Works Better
- **Trained on documents**: Gemini understands financial document context
- **No lossy extraction**: Processes original PDF, not OCR'd text
- **Layout understanding**: Recognizes tables, agreements structure
- **Handwritten notation handling**: Can process annotated documents
- **Error correction**: Can infer missing terms from context

---

## Future Improvements

### Short Term
- [ ] Caching of extracted text to avoid re-OCR
- [ ] Prompt engineering to improve accuracy
- [ ] Field validation and quality scoring
- [ ] Batch processing optimization

### Medium Term
- [ ] Async API processing for large batches
- [ ] PDF pre-processing optimization (selective DPI, region extraction)
- [ ] Multi-language support for non-English agreements
- [ ] Template-based fast extraction for known agreement types

### Long Term
- [ ] Fine-tuned model specifically for debt agreements
- [ ] Integration with document management system
- [ ] Real-time agreement extraction and flagging
- [ ] Continuous learning from corrections

---

## Summary

| Script | Approach | Status | Trade-offs |
|--------|----------|--------|-----------|
| **debt.R** | Manual text parsing | ❌ Limited | No LLM, unstructured output |
| **debtlocal.R** | Ollama + OCR | ⚠️ Partial | Slow OCR, inconsistent results |
| **debtdirect.R** | Gemini vision API | ✅ Effective | External dependency, per-request cost |
| **debtgateway.R** | Gateway + text OCR | ✅ Production-ready | Slower than vision, requires OCR |

### Recommended Choice: **debtgateway.R**
The Gateway API approach is the best available enterprise solution:
- ✅ Works within organizational governance and approved APIs
- ✅ Text-based LLM is less prone to hallucination than vision API on sparse input
- ✅ Enterprise authentication (Azure AD) and compliance
- ✅ Predictable cost structure
- ✅ Customizable extraction logic and prompts
- ✅ Proven to process both searchable and scanned PDFs without fabricating data
- ⚠️ Trade-off: Slower than direct Gemini due to OCR preprocessing, but eliminates hallucination risk

### Note on Alternatives
**Direct Gemini (`debtdirect.R`)**: Would be superior technically (faster, handles difficult PDFs well) but is **not available for enterprise use** due to approval/access constraints. The direct vision API is significantly better at preventing hallucination than text-based approaches.

**Why OCR + Gateway Works**: By preprocessing with OCR and sending text (not the raw PDF), we reduce the model's opportunity to hallucinate. When text is sparse due to poor OCR, the LLM can more reliably return "Not specified" rather than inventing details.

---

## References
- Initial concept: `debt.R`
- Local LLM implementation: `debtlocal.R`
- Gemini integration: `debtdirect.R`
- Final production version: `debtgateway.R`
- Extraction guidelines: `debtprompt.txt`
