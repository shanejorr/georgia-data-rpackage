# Georgia benefit programs. Only the public input contract is kept locally.
benefit_error <- function(message, code = "invalid_benefit_input") {
  abort_gcd(message, code = code, call = NULL)
}

benefit_bad_response <- function() {
  benefit_error("Unexpected calculator response.", "invalid_response")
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
#' Check [gcd_benefit_coverage()] for a particular date before collecting facts.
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
  if (!is.list(result) || is.null(result$status)) benefit_bad_response()
  types <- c(as_of = "date", valid_from = "date", valid_until = "date")
  apply_schema_types(records_to_tibble(list(result)), types)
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

benefit_post <- function(benefit, operation, body) {
  req <- gcd_request(c("benefits", benefit, operation), cache = FALSE)
  req <- httr2::req_options(req, followlocation = FALSE)
  req <- httr2::req_body_json(req, body, auto_unbox = TRUE, digits = NA,
                              null = "null", na = "null")
  # Avoid echoing the call or an error envelope that could contain facts.
  resp <- gcd_perform(req, service = "benefits", call = NULL)
  if (httr2::resp_status(resp) != 200L) benefit_bad_response()
  tryCatch(resp_json(resp), error = function(e) benefit_bad_response())
}

#' Assess One Georgia Benefit Case
#'
#' Start with partial facts and follow the first applicable question.
#' Supply the confirmed inputs and returned `ruleset_id` on the next call.
#' Keep the response private, especially when requesting a trace.
#' @inheritParams gcd_benefit_inputs
#' @param ... Named facts from [gcd_benefit_inputs()]. Supply known zeroes
#'   and `FALSE` explicitly. Leave out unconfirmed facts.
#' @param include_trace Logical. Request the case's calculation and inputs.
#' @returns A named list with submitted inputs, status, questions, release,
#'   payment period, source identifiers and amount. Unresolved amounts are
#'   `NULL`. Check `status` before using the amount.
#' @family benefits
#' @export
#' @examplesIf interactive()
#' gcd_assess_benefit("wic_produce", state = "GA", as_of = "2027-01-01")
gcd_assess_benefit <- function(benefit, ..., include_trace = FALSE) {
  benefit <- benefit_id(benefit)
  if (!rlang::is_bool(include_trace)) benefit_error("Use a logical include_trace.")
  facts <- list(...)
  schema <- benefit_schema(benefit, benefit_names(facts), FALSE)
  body <- benefit_facts(facts, schema, FALSE)
  body$include_trace <- include_trace
  result <- benefit_post(benefit, "assess", body)
  if (!is.list(result) || is.null(result$status)) benefit_bad_response()
  result
}

benefit_result <- function(records) {
  money <- c("payment_standard_usd", "utility_allowance_usd", "owner_payment_usd",
             "utility_reimbursement_usd", "estimated_benefit_usd")
  result <- c("status", "reason", "ruleset_id", "amount_period", "source_ids", money)
  # Different chunks can have different numbers of flattened child columns.
  fields <- unique(unlist(lapply(records, names)))
  fields <- c(setdiff(fields, result), intersect(result, fields))
  records <- lapply(records, function(row) {
    refs <- row$source_ids
    if (is_string(refs)) {
      refs <- tryCatch(jsonlite::parse_json(refs), error = function(e) benefit_bad_response())
    }
    if (!is.list(refs) || !all(vapply(refs, is_string, logical(1)))) benefit_bad_response()
    row$source_ids <- as.character(unlist(refs))
    row
  })
  df <- records_to_tibble(records, fields, list_cols = "source_ids")
  types <- c(case_id = "string", unit_zip = "string", ruleset_id = "string",
             submitted_ruleset_id = "string", stats::setNames(rep("number", length(money)), money))
  apply_schema_types(df, types)
}

estimate_cases <- function(benefit, facts, data, typed) {
  benefit <- benefit_id(benefit)
  keys <- benefit_names(facts)
  if (!is.null(data)) {
    if (!is.data.frame(data) || !nrow(data)) {
      benefit_error("Supply a data frame with at least one case.")
    }
    if (length(intersect(keys, benefit_names(data)))) {
      benefit_error("A fact cannot appear in both data and named arguments.")
    }
  }
  schema <- benefit_schema(benefit, c(keys, names(data)), typed)
  shared <- benefit_facts(facts, schema, typed)
  n <- if (is.null(data)) 1L else nrow(data)
  chunks <- lapply(seq.int(1L, n, by = 1000L), function(first) {
    indices <- seq.int(first, min(n, first + 999L))
    rows <- lapply(indices, function(i) {
      if (!length(data)) return(shared)
      row <- lapply(data, function(column) column[[i]])
      c(shared, benefit_facts(row, schema, FALSE))
    })
    values <- benefit_post(benefit, "estimate", list(rows = rows))
    if (length(values) != length(indices) || !all(vapply(seq_along(rows), function(j) {
      row <- values[[j]]
      is.list(row) && all(c("status", "estimated_benefit_usd") %in% names(row)) &&
        identical(rows[[j]]$case_id, row$case_id)
    }, logical(1)))) benefit_bad_response()
    values
  })
  benefit_result(do.call(c, chunks))
}

#' Estimate One Georgia Benefit for One or Many Cases
#'
#' Submit confirmed household inputs in a private POST body. The package
#' never caches requests or responses for estimates. For program-specific
#' arguments use a shortcut such as [gcd_estimate_snap()] or
#' [gcd_estimate_wic()]. Use [gcd_assess_benefit()] for missing facts.
#'
#' @inheritParams gcd_benefit_inputs
#' @param ... Named facts. Without `data`, supply one case. With `data`,
#'   these values apply to all rows and cannot duplicate column names.
#' @param data Optional data frame with one row per case and only API
#'   input columns. Use text for `case_id` and ZIP codes. Use list-columns
#'   for nested records. Requests contain up to 1,000 rows each.
#' @returns A tibble with submitted fields, `status`, `reason`, `ruleset_id`,
#'   `amount_period`, a `source_ids` list-column and `estimated_benefit_usd`.
#'   Rows retain input order. Voucher results also report the applicable payment
#'   standard, utility allowance, owner payments and utility reimbursements.
#'   Only `estimated` and `ineligible` resolve an
#'   amount. For `needs_input`, `invalid_input` or `unavailable_rules`, keep
#'   the amount missing. Never replace it with zero.
#' @family benefits
#' @export
#' @examplesIf interactive()
#' gcd_estimate_benefit("wic_produce", state = "GA", as_of = "2027-01-01",
#'                      issued_package = "child", substitution = "none")
#' cases <- data.frame(case_id = c("001", "002"),
#'                     issued_package = c("child", "pregnant"))
#' gcd_estimate_wic(data = cases, state = "GA", as_of = "2027-01-01",
#'                  substitution = "none")
gcd_estimate_benefit <- function(benefit, ..., data = NULL) {
  estimate_cases(benefit, list(...), data, typed = FALSE)
}
