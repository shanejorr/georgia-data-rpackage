# Georgia benefit programs. Only the public input contract is kept locally.
benefit_error <- function(message, code = "invalid_benefit_input") {
  abort_gcd(message, code = code, call = NULL)
}

benefit_bad_response <- function() {
  benefit_error("Unexpected calculator response.", "invalid_response")
}

# Each benefit's output columns are fixed: the same names, order and types for
# any input. tests/testthat/fixtures/benefit-columns.json lists them, and the
# Python package commits an identical copy. Submitted facts are not echoed,
# because the API flattens nested facts into a varying number of columns
# (children_1_...).
benefit_references <- c("policy_references", "source_ids")
benefit_head <- c("case_id", "status", "reason_code", "reason", "reason_params", "questions")
benefit_middle <- c("ruleset_id", "amount_period", "engine_revision", "schedule_sha256",
                    "withdrawn", benefit_references)
# Result columns a program reports before estimated_benefit_usd.
benefit_result_columns <- list(
  hcv_tenant_based = c("payment_standard_usd", "utility_allowance_usd",
                       "owner_payment_usd", "utility_reimbursement_usd")
)
benefit_question_columns <- c("field", "unit", "type", "choices", "code", "question",
                              "why", "answer_state")
benefit_release_types <- c(
  benefit_id = "string", ruleset_id = "string", valid_from = "date",
  valid_until = "date", valid_through = "date", released_at = "datetime",
  withdrawn = "boolean", schedule_sha256 = "string", selected_today = "boolean"
)

benefit_amounts <- function(benefit) {
  c(benefit_result_columns[[benefit]], "estimated_benefit_usd")
}

benefit_estimate_columns <- function(benefit) {
  c(benefit_head, benefit_middle, benefit_amounts(benefit))
}

benefit_assessment_keys <- function(benefit) {
  c(benefit_estimate_columns(benefit), "calculation", "submitted_inputs", "trace")
}

benefit_estimate_types <- function(benefit) {
  columns <- setdiff(benefit_estimate_columns(benefit), benefit_references)
  types <- stats::setNames(rep("string", length(columns)), columns)
  types[["withdrawn"]] <- "boolean"
  types[benefit_amounts(benefit)] <- "number"
  types
}

benefit_lang <- function(lang) {
  if (!is_string(lang) || !lang %in% c("en", "es")) {
    benefit_error('Use lang = "en" or lang = "es".')
  }
  lang
}

benefit_id <- function(x) {
  if (!is_string(x) || !grepl("^[a-z][a-z0-9_]*$", x)) {
    benefit_error("Use a benefit_id from gcd_benefits().")
  }
  x
}

benefit_catalog <- function() {
  items <- gcd_get_json("benefits")
  if (!is.list(items) || !all(vapply(items, function(x) {
    is.list(x) && all(c("benefit_id", "fact_schema") %in% names(x))
  }, logical(1)))) benefit_bad_response()
  items
}

benefit_live_schema <- function(benefit) {
  for (item in benefit_catalog()) {
    if (identical(item$benefit_id, benefit)) return(item$fact_schema %||% list())
  }
  benefit_error("Unknown benefit. See gcd_benefits().", "unknown_benefit")
}

benefit_parts <- function(node, schema) {
  parts <- lapply(node$anyOf %||% list(node), function(part) {
    ref <- part[["$ref"]]
    if (!is.null(ref)) part <- schema[["$defs"]][[sub("^.*/", "", ref)]]
    if (!identical(part$type, "null")) part
  })
  compact(parts)
}

#' List Georgia Benefits
#'
#' Check [gcd_benefit_coverage()] for a particular date before collecting facts,
#' and [gcd_benefit_releases()] for the approved rule releases.
#' @returns A tibble with one row per benefit. Columns are `benefit_id`,
#'   `amount_period`, `unit`, `payee`, `coverage` and `has_input_schema`.
#' @family benefits
#' @export
#' @examplesIf interactive()
#' gcd_benefits()
gcd_benefits <- function() {
  records <- lapply(benefit_catalog(), function(x) {
    x$has_input_schema <- !is.null(x$fact_schema)
    x
  })
  fields <- c("benefit_id", "amount_period", "unit", "payee", "coverage",
              "has_input_schema")
  records_to_tibble(records, fields)
}

#' Look Up Georgia Benefit Inputs
#'
#' Lists the API's current fields, including paths such as
#' `children[].age_band`. The required flag applies within the containing
#' object. Use [gcd_assess_benefit()] for conditional requirements.
#' @param benefit Exact `benefit_id` from [gcd_benefits()].
#' @returns A tibble with `field`, `type`, `required`, `choices` (a list-column)
#'   and `description`. An empty table means no published schema.
#' @family benefits
#' @export
#' @examplesIf interactive()
#' gcd_benefit_inputs("ga_caps")
gcd_benefit_inputs <- function(benefit) {
  schema <- benefit_live_schema(benefit_id(benefit))
  rows <- list()
  visit <- function(obj, prefix) {
    for (name in names(obj$properties)) {
      prop <- obj$properties[[name]]
      parts <- benefit_parts(prop, schema)
      kinds <- vapply(parts, function(x) x$format %||% x$type %||% "any", "")
      choices <- unlist(lapply(parts, function(p) {
        p$enum %||% p$const %||% p$items$enum
      }))
      rows[[length(rows) + 1L]] <<- list(
        field = paste0(prefix, name),
        type = paste(unique(kinds), collapse = " | "),
        required = name %in% obj$required,
        choices = as.character(choices),
        description = prop$description %||% prop$title
      )
      for (part in parts) {
        if (!is.null(part$items)) {
          for (child in benefit_parts(part$items, schema)) {
            visit(child, paste0(prefix, name, "[]."))
          }
        } else if (!is.null(part$properties)) {
          visit(part, paste0(prefix, name, "."))
        }
      }
    }
  }
  visit(schema, "")
  fields <- c("field", "type", "required", "choices", "description")
  df <- records_to_tibble(rows, fields, list_cols = "choices")
  apply_schema_types(df, c(required = "boolean"))
}

benefit_date <- function(x) {
  if (inherits(x, "Date")) x <- as.character(x)
  if (!is_string(x) || !grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", x) ||
      is.na(as.Date(x, format = "%Y-%m-%d"))) {
    benefit_error("Use a calendar date in YYYY-MM-DD format.")
  }
  x
}

#' Check Georgia Benefit Coverage
#'
#' Public schedule lookup. These arguments travel in a URL. Never include
#' personal details. Use [gcd_assess_benefit()] for private household facts.
#' @inheritParams gcd_benefit_inputs
#' @param as_of Georgia date as a Date or YYYY-MM-DD.
#' @param ruleset_id Optional release ID to check.
#' @param administering_pha,unit_zip,unit_county Optional voucher authority,
#'   proposed unit ZIP (text) and county for resolving ambiguous ZIP codes.
#' @param provider_county Optional CAPS provider county.
#' @param confirmed_hadc_jurisdiction,confirmed_dca_schedule Optional logical
#'   confirmation by the relevant agency. Omit if unknown.
#' @returns A one-row tibble with the benefit, date, state, status, scope,
#'   validity interval and selected release. `as_of`, `valid_from` and
#'   `valid_until` are Dates. The end date is exclusive.
#'   Release details include `engine_revision`, `schedule_sha256` and
#'   `withdrawn` when reported.
#' @family benefits
#' @export
#' @examplesIf interactive()
#' gcd_benefit_coverage("snap", "2027-01-01")
gcd_benefit_coverage <- function(benefit, as_of, ruleset_id = NULL,
                                 administering_pha = NULL, unit_zip = NULL,
                                 unit_county = NULL, provider_county = NULL,
                                 confirmed_hadc_jurisdiction = NULL,
                                 confirmed_dca_schedule = NULL) {
  query <- compact(list(
    as_of = benefit_date(as_of), ruleset_id = ruleset_id,
    administering_pha = administering_pha, unit_zip = unit_zip,
    unit_county = unit_county, provider_county = provider_county,
    confirmed_hadc_jurisdiction = confirmed_hadc_jurisdiction,
    confirmed_dca_schedule = confirmed_dca_schedule
  ))
  for (key in names(query)) {
    if (startsWith(key, "confirmed_")) {
      if (!rlang::is_bool(query[[key]])) {
        benefit_error("Use a logical value for agency confirmation.")
      }
      query[[key]] <- tolower(as.character(query[[key]]))
    } else if (!is_string(query[[key]])) {
      benefit_error("Use text for lookup identifiers.")
    }
  }
  result <- gcd_get_json(c("benefits", benefit_id(benefit), "coverage"), query)
  if (!is.list(result) || is.null(result[["status"]])) benefit_bad_response()
  types <- c(as_of = "date", valid_from = "date", valid_until = "date",
             benefit_provenance_types)
  apply_schema_types(records_to_tibble(list(result)), types)
}

#' List Georgia Benefit Rule Releases
#'
#' Lists the approved, dated rule releases of every benefit, or of one. The
#' list holds no household facts.
#' @param benefit Optional exact `benefit_id` from [gcd_benefits()]. Leave
#'   `NULL` for every benefit.
#' @returns A tibble with one row per release, newest first within each
#'   benefit, benefits in catalog order: `benefit_id`, `ruleset_id`,
#'   `valid_from`, `valid_until` (exclusive), `valid_through` (the last date
#'   covered), `released_at` (UTC), `withdrawn`, `schedule_sha256` and
#'   `selected_today`. `selected_today` marks the release an unpinned request
#'   dated today, in Georgia, uses. A withdrawn release is never selected,
#'   but its `ruleset_id` can still be pinned to replay an earlier estimate.
#'   The columns are the same for every call.
#' @family benefits
#' @export
#' @examplesIf interactive()
#' gcd_benefit_releases("hcv_tenant_based")
gcd_benefit_releases <- function(benefit = NULL) {
  query <- if (is.null(benefit)) list() else list(benefit_id = benefit_id(benefit))
  result <- gcd_get_json(c("benefits", "releases"), query)
  items <- if (is.list(result) && !is.null(names(result))) result[["releases"]]
  if (!is.list(items) || !all(vapply(items, function(x) {
    is.list(x) && !is.null(names(x))
  }, logical(1)))) {
    benefit_bad_response()
  }
  df <- records_to_tibble(items, names(benefit_release_types))
  apply_schema_types(df, benefit_release_types)
}

# Only installed public schemas may be reused. Never keep submitted facts.
benefit_schemas <- local({
  schemas <- NULL
  function() {
    if (is.null(schemas)) {
      path <- system.file("benefits.json", package = "georgiacivicdata", mustWork = TRUE)
      items <- jsonlite::fromJSON(path, simplifyVector = FALSE)
      schemas <<- stats::setNames(
        lapply(items, function(x) x$fact_schema %||% list()),
        vapply(items, function(x) x$benefit_id, "")
      )
    }
    schemas
  }
})

benefit_schema <- function(benefit, keys, typed) {
  schema <- benefit_schemas()[[benefit]]
  common <- c("as_of", "state", "case_id", "ruleset_id")
  known <- names(schema$properties) %||% common
  if (!typed && (is.null(schema) || length(setdiff(keys, known)))) {
    schema <- benefit_live_schema(benefit)
  }
  if (!length(schema)) {
    schema <- list(properties = stats::setNames(
      lapply(common, function(x) list(type = "string")), common
    ))
  }
  if (length(setdiff(keys, names(schema$properties)))) {
    benefit_error("Unexpected inputs. Select only columns in gcd_benefit_inputs().")
  }
  schema
}

benefit_names <- function(x) {
  keys <- names(x)
  if (length(x) && (is.null(keys) || anyNA(keys) ||
                    any(!nzchar(keys)) || anyDuplicated(keys))) {
    benefit_error("Supply each fact once, by its exact name.")
  }
  keys
}

benefit_value <- function(x, node, schema, strict) {
  if (is.null(x)) return(NULL)
  if (inherits(x, "Date")) x <- as.character(x)
  if (is.factor(x)) x <- as.character(x)
  if (is.atomic(x) && length(x) == 1L) {
    if (is.na(x)) return(NULL)
    if (is.character(x) && x %in% c("unknown", "declined")) return(x)
  }
  parts <- benefit_parts(node, schema)
  kinds <- vapply(parts, function(p) p$type, "")
  if ("array" %in% kinds) {
    child <- parts[[match("array", kinds)]]$items
    if (is.data.frame(x) || (is.list(x) && length(names(x)))) {
      benefit_error("Supply a list of records or a vector for an array.")
    }
    return(unname(lapply(x, benefit_value, child, schema, strict)))
  }
  if ("object" %in% kinds) {
    if (!is.list(x) || is.data.frame(x)) benefit_error("Supply a named record.")
    props <- parts[[match("object", kinds)]]$properties
    if (length(setdiff(benefit_names(x), names(props)))) {
      benefit_error("Unexpected nested fields. Check gcd_benefit_inputs().")
    }
    return(benefit_facts(x, list(properties = props, `$defs` = schema[["$defs"]]), strict))
  }
  if (!is.atomic(x) || length(x) != 1L || !is.null(dim(x))) {
    benefit_error("Use data for multiple cases. This fact requires a scalar.")
  }
  if (is.numeric(x) && !is.finite(x)) benefit_error("Use finite amounts.")
  if (strict) {
    valid <- ("string" %in% kinds && is.character(x)) ||
      ("number" %in% kinds && is.numeric(x)) ||
      ("boolean" %in% kinds && is.logical(x)) ||
      ("integer" %in% kinds && is.numeric(x) && x == trunc(x))
    if (!valid) benefit_error("Incorrect input type. Check gcd_benefit_inputs().")
    if (identical(parts[[1]]$format, "date")) benefit_date(x)
    choices <- unlist(lapply(parts, function(p) p$enum %||% p$const))
    if (length(choices) && !x %in% choices) {
      benefit_error("Invalid benefit choice. Check gcd_benefit_inputs().")
    }
  }
  unname(x)
}

benefit_facts <- function(facts, schema, strict) {
  keys <- intersect(names(schema$properties), names(facts))
  out <- lapply(keys, function(k) {
    benefit_value(facts[[k]], schema$properties[[k]], schema, strict)
  })
  stats::setNames(out, keys %||% character())
}

benefit_provenance_types <- c(engine_revision = "string", schedule_sha256 = "string",
                              withdrawn = "boolean")

benefit_post <- function(benefit, operation, body, spreadsheet_safe = NULL, lang = NULL) {
  # /estimate takes lang in its query string; /assess takes it in the body.
  query <- compact(list(lang = lang,
                        spreadsheet_safe = if (isTRUE(spreadsheet_safe)) "true"))
  req <- gcd_request(c("benefits", benefit, operation), query, cache = FALSE)
  if (!is.null(spreadsheet_safe)) req <- httr2::req_headers(req, Accept = "text/csv")
  req <- httr2::req_options(req, followlocation = FALSE)
  req <- httr2::req_body_json(req, body, auto_unbox = TRUE, digits = NA,
                              null = "null", na = "null")
  # Avoid echoing the call or an error envelope that could contain facts.
  resp <- gcd_perform(req, service = "benefits", call = NULL)
  if (httr2::resp_status(resp) != 200L) benefit_bad_response()
  if (!is.null(spreadsheet_safe)) {
    if (!identical(httr2::resp_content_type(resp), "text/csv") ||
        (spreadsheet_safe && !identical(httr2::resp_header(resp, "content-disposition"),
          'attachment; filename="benefits-spreadsheet.csv"'))) {
      benefit_bad_response()
    }
    return(tryCatch(httr2::resp_body_string(resp, encoding = "UTF-8"),
                    error = function(e) benefit_bad_response()))
  }
  tryCatch(resp_json(resp), error = function(e) benefit_bad_response())
}

#' Assess One Georgia Benefit Case
#'
#' Start with partial facts and follow the first applicable question.
#' Supply the confirmed inputs and returned `ruleset_id` on the next call.
#' Keep the response private, especially when requesting a trace.
#' @inheritParams gcd_benefit_inputs
#' @param ... Structured, named facts from [gcd_benefit_inputs()]. Supply known zeroes
#'   and `FALSE` explicitly. Leave out unconfirmed facts.
#' @param include_trace Logical. Request the case's calculation and inputs.
#' @param lang `"en"` (the default) or `"es"`: the language of the reason, the
#'   questions and the calculation lines. Codes, field names, choices and
#'   amounts do not change.
#' @returns A named list with the same elements, in the same order, for every
#'   assessment of a benefit: the benefit's estimate columns (`case_id`,
#'   `status`, `reason_code`, `reason`, `reason_params`, `questions`,
#'   `ruleset_id`, `amount_period`, `engine_revision`, `schedule_sha256`,
#'   `withdrawn`, `policy_references`, `source_ids`, any program amounts and
#'   `estimated_benefit_usd`), then `calculation`, `submitted_inputs` and
#'   `trace`. `reason_params` is a named list and `questions` a tibble with one
#'   row per question (`field`, `unit`, `type`, `choices`, `code`, `question`,
#'   `why`, `answer_state`), with no rows when none is needed. Missing values
#'   are typed `NA`, lists are empty vectors, and `trace` is `NULL` unless
#'   requested. Branch on `reason_code`, not on the `reason` text. Check
#'   `status` before using the amount.
#' @family benefits
#' @export
#' @examplesIf interactive()
#' gcd_assess_benefit("wic_produce", state = "GA", as_of = "2027-01-01")
#' gcd_assess_benefit("wic_produce", state = "GA", as_of = "2027-01-01",
#'                    issued_package = "child", lang = "es")
gcd_assess_benefit <- function(benefit, ..., include_trace = FALSE, lang = "en") {
  benefit <- benefit_id(benefit)
  if (!rlang::is_bool(include_trace)) benefit_error("Use a logical include_trace.")
  lang <- benefit_lang(lang)
  facts <- list(...)
  schema <- benefit_schema(benefit, benefit_names(facts), FALSE)
  body <- benefit_facts(facts, schema, FALSE)
  body$include_trace <- include_trace
  body$lang <- lang
  result <- benefit_post(benefit, "assess", body)
  if (!is.list(result) || is.null(names(result)) || is.null(result[["status"]])) {
    benefit_bad_response()
  }
  benefit_assessment(benefit, result)
}

benefit_text <- function(x) {
  if (is.null(x)) return(NA_character_)
  if (!is_string(x)) benefit_bad_response()
  x
}

benefit_flag <- function(x) {
  if (is.null(x)) return(NA)
  if (!rlang::is_bool(x)) benefit_bad_response()
  x
}

benefit_amount <- function(x) {
  if (is.null(x)) return(NA_real_)
  if (!is.numeric(x) || length(x) != 1L || is.na(x)) benefit_bad_response()
  as.double(x)
}

# A character vector, from a list of strings or the JSON text of one.
benefit_strings <- function(x) {
  if (is.null(x)) return(character())
  if (is_string(x)) {
    x <- tryCatch(jsonlite::parse_json(x), error = function(e) benefit_bad_response())
  }
  if (!is.list(x) || !is.null(names(x)) || !all(vapply(x, is_string, logical(1)))) {
    benefit_bad_response()
  }
  as.character(unlist(x))
}

benefit_record <- function(x) {
  if (is.null(x) || identical(x, list())) return(stats::setNames(list(), character()))
  if (!is.list(x) || is.null(names(x))) benefit_bad_response()
  x
}

benefit_questions <- function(x) {
  if (is.null(x)) x <- list()
  if (!is.list(x) || !is.null(names(x)) || !all(vapply(x, function(q) {
    is.list(q) && !is.null(names(q))
  }, logical(1)))) {
    benefit_bad_response()
  }
  records <- lapply(x, function(q) {
    record <- lapply(setdiff(benefit_question_columns, "choices"), function(key) {
      benefit_text(q[[key]])
    })
    names(record) <- setdiff(benefit_question_columns, "choices")
    choices <- q[["choices"]] %||% list()
    if (!is.list(choices) && !is.atomic(choices)) benefit_bad_response()
    record$choices <- as.character(unlist(choices))
    record[benefit_question_columns]
  })
  df <- records_to_tibble(records, benefit_question_columns, list_cols = "choices")
  types <- setdiff(benefit_question_columns, "choices")
  df <- apply_schema_types(df, stats::setNames(rep("string", length(types)), types))
  df$choices <- lapply(df$choices, as.character)
  df
}

benefit_assessment <- function(benefit, raw) {
  submitted <- benefit_record(raw[["submitted_inputs"]])
  trace <- raw[["trace"]]
  if (!is.null(trace) && (!is.list(trace) || is.null(names(trace)))) benefit_bad_response()
  case_id <- submitted[["case_id"]]
  out <- list(case_id = if (is_string(case_id)) case_id else NA_character_)
  for (key in c("status", "reason_code", "reason")) out[[key]] <- benefit_text(raw[[key]])
  out["reason_params"] <- list(benefit_record(raw[["reason_params"]]))
  out["questions"] <- list(benefit_questions(raw[["questions"]]))
  for (key in c("ruleset_id", "amount_period", "engine_revision", "schedule_sha256")) {
    out[[key]] <- benefit_text(raw[[key]])
  }
  out$withdrawn <- benefit_flag(raw[["withdrawn"]])
  for (key in benefit_references) out[key] <- list(benefit_strings(raw[[key]]))
  for (key in benefit_amounts(benefit)) out[[key]] <- benefit_amount(raw[[key]])
  out["calculation"] <- list(benefit_strings(raw[["calculation"]]))
  out["submitted_inputs"] <- list(submitted)
  c(out, list(trace = trace))
}

# One estimate row with exactly the program's columns.
benefit_row <- function(raw, columns) {
  if (!is.list(raw) || is.null(names(raw))) benefit_bad_response()
  row <- lapply(columns, function(key) {
    value <- raw[[key]]
    if (key %in% benefit_references) return(benefit_strings(value))
    if (key == "withdrawn") return(benefit_flag(value))
    if (endsWith(key, "_usd")) return(benefit_amount(value))
    # reason_params and questions stay the API's JSON text: their shape varies.
    benefit_text(value)
  })
  names(row) <- columns
  row
}

benefit_result <- function(benefit, records) {
  columns <- benefit_estimate_columns(benefit)
  rows <- lapply(records, benefit_row, columns = columns)
  df <- records_to_tibble(rows, columns, list_cols = benefit_references)
  for (key in benefit_references) df[[key]] <- lapply(df[[key]], as.character)
  apply_schema_types(df, benefit_estimate_types(benefit))
}

benefit_batches <- function(benefit, facts, data, typed, submit, single_batch = FALSE) {
  benefit <- benefit_id(benefit)
  keys <- benefit_names(facts)
  if (!is.null(data)) {
    if (!is.data.frame(data) || (single_batch && !nrow(data))) {
      benefit_error("Supply a data frame with at least one case.")
    }
    if (length(intersect(keys, benefit_names(data)))) {
      benefit_error("A fact cannot appear in both data and named arguments.")
    }
  }
  n <- if (is.null(data)) 1L else nrow(data)
  if (single_batch && n > 1000L) benefit_error("CSV export accepts at most 1,000 cases per call.")
  schema <- benefit_schema(benefit, c(keys, names(data)), typed)
  shared <- benefit_facts(facts, schema, typed)
  if (!n) return(list())
  lapply(seq.int(1L, n, by = 1000L), function(first) {
    indices <- seq.int(first, min(n, first + 999L))
    rows <- lapply(indices, function(i) {
      if (!length(data)) return(shared)
      row <- lapply(data, function(column) column[[i]])
      c(shared, benefit_facts(row, schema, FALSE))
    })
    submit(benefit, rows)
  })
}

estimate_cases <- function(benefit, facts, data, typed, lang = "en") {
  lang <- benefit_lang(lang)
  chunks <- benefit_batches(benefit, facts, data, typed, function(program, rows) {
    values <- benefit_post(program, "estimate", list(rows = rows), lang = lang)
    if (!is.list(values) || !is.null(names(values)) || length(values) != length(rows) ||
        !all(vapply(seq_along(rows), function(j) {
      row <- values[[j]]
      is.list(row) && all(c("status", "estimated_benefit_usd") %in% names(row)) &&
        identical(rows[[j]][["case_id"]], row[["case_id"]])
    }, logical(1)))) benefit_bad_response()
    values
  })
  benefit_result(benefit_id(benefit), do.call(c, chunks))
}

#' Estimate One Georgia Benefit for One or Many Cases
#'
#' Submit confirmed household inputs in a private POST body. The package
#' never caches requests or responses for estimates. For program-specific
#' arguments use a shortcut such as [gcd_estimate_snap()] or
#' [gcd_estimate_wic()]. Use [gcd_assess_benefit()] for missing facts.
#' Results are estimates, not eligibility decisions.
#'
#' @inheritParams gcd_benefit_inputs
#' @param ... Named facts. Without `data`, supply one case. With `data`,
#'   these values apply to all rows and cannot duplicate column names.
#' @param data Optional data frame with one row per case and only API
#'   input columns. Use text for `case_id` and ZIP codes. Use list-columns
#'   for nested records. Requests contain up to 1,000 rows each. A data
#'   frame with no rows returns an empty result without a request.
#' @param lang `"en"` (the default) or `"es"`: the language of the reason and
#'   question text. Codes and amounts do not change.
#' @returns A tibble with one row per case, in input order, and the same
#'   columns and types on every call for a benefit: `case_id`, `status`,
#'   `reason_code`, `reason`, `reason_params`, `questions`, `ruleset_id`,
#'   `amount_period`, `engine_revision`, `schedule_sha256`, `withdrawn`,
#'   `policy_references`, `source_ids`, any program amounts and
#'   `estimated_benefit_usd`. Submitted facts are not repeated: join the
#'   result to your cases by row order or `case_id`. `reason_params` and
#'   `questions` are the API's JSON text. `policy_references` and
#'   `source_ids` are list-columns of character vectors. Branch on
#'   `reason_code`, not on the `reason` text. Voucher results add
#'   `payment_standard_usd`, `utility_allowance_usd`, `owner_payment_usd`
#'   and `utility_reimbursement_usd`. Only `estimated` and `ineligible`
#'   resolve an amount. For `needs_input`, `invalid_input` or
#'   `unavailable_rules`, keep the amount missing. Never replace it with zero.
#' @family benefits
#' @export
#' @examplesIf interactive()
#' gcd_estimate_benefit("wic_produce", state = "GA", as_of = "2027-01-01",
#'                      issued_package = "child", substitution = "none")
#' cases <- data.frame(case_id = c("001", "002"),
#'                     issued_package = c("child", "pregnant"))
#' gcd_estimate_wic(data = cases, state = "GA", as_of = "2027-01-01",
#'                  substitution = "none")
gcd_estimate_benefit <- function(benefit, ..., data = NULL, lang = "en") {
  estimate_cases(benefit, list(...), data, typed = FALSE, lang = lang)
}

#' Export Georgia Benefit Estimates as CSV
#'
#' Export up to 1,000 cases for one benefit using the same facts as
#' [gcd_estimate_benefit()]. The CSV contains submitted facts. Keep it private.
#'
#' @inheritParams gcd_estimate_benefit
#' @param spreadsheet_safe Logical. Use `TRUE` for a spreadsheet. The API
#'   prefixes potentially formula-like text cells and headers with an
#'   apostrophe. `FALSE` returns raw CSV.
#' @returns A character string containing the API's CSV in input order.
#'   Unlike [gcd_estimate_benefit()], it repeats the submitted facts, with
#'   nested facts in numbered columns such as `children_1_age_band`, so its
#'   columns depend on the cases. Missing amounts are blank.
#'   `reason_params`, `questions`, `source_ids` and `policy_references` are
#'   JSON text.
#' @family benefits
#' @export
#' @examplesIf interactive()
#' csv_text <- gcd_estimate_benefit_csv(
#'   "wic_produce", as_of = "2027-01-01", state = "GA",
#'   issued_package = "child", substitution = "none", spreadsheet_safe = TRUE
#' )
gcd_estimate_benefit_csv <- function(benefit, ..., data = NULL, spreadsheet_safe = FALSE,
                                     lang = "en") {
  if (!rlang::is_bool(spreadsheet_safe)) benefit_error("Use a logical spreadsheet_safe.")
  lang <- benefit_lang(lang)
  export <- function(program, rows) {
    benefit_post(program, "estimate", list(rows = rows), spreadsheet_safe = spreadsheet_safe,
                 lang = lang)
  }
  benefit_batches(benefit, list(...), data, typed = FALSE, submit = export, single_batch = TRUE)[[1L]]
}
