# Contract checks use synthetic cases and the reviewed public schema only.

# The Python package commits an identical benefit-columns.json and checks the
# same digest. Change the file and this constant in both packages together.
benefit_columns_md5 <- "23b784ff3f0c467d92a2cdfc7909c3fc"

benefit_spec <- function() fixture_json("benefit-columns.json")

spec_names <- function(spec) vapply(spec, function(x) x[[1]], "")

# The tibble has exactly the spec's columns, in order, with its types.
expect_benefit_frame <- function(df, spec) {
  expect_s3_class(df, "tbl_df")
  expect_identical(names(df), spec_names(spec))
  for (pair in spec) {
    x <- df[[pair[[1]]]]
    ok <- switch(pair[[2]],
      string = , json = is.character(x),
      boolean = is.logical(x),
      number = is.double(x),
      date = inherits(x, "Date"),
      datetime = inherits(x, "POSIXct") && identical(attr(x, "tzone"), "UTC"),
      `list<string>` = is.list(x) && all(vapply(x, is.character, logical(1))),
      stop("Unknown type ", pair[[2]])
    )
    expect_true(ok, label = pair[[1]])
  }
}

expect_benefit_assessment <- function(x, benefit) {
  spec <- benefit_spec()
  expect_identical(names(x), spec_names(spec$assessment[[benefit]]))
  for (pair in spec$assessment[[benefit]]) {
    v <- x[[pair[[1]]]]
    ok <- switch(pair[[2]],
      string = is.character(v) && length(v) == 1L,
      boolean = is.logical(v) && length(v) == 1L,
      number = is.double(v) && length(v) == 1L,
      `list<string>` = is.character(v),
      record = (is.list(v) && !is.data.frame(v) && !is.null(names(v))) ||
        (pair[[1]] == "trace" && is.null(v)),
      table = {
        expect_benefit_frame(v, spec$questions)
        TRUE
      },
      stop("Unknown type ", pair[[2]])
    )
    expect_true(ok, label = pair[[1]])
  }
}

# The API's flattening of submitted facts: children_1_age_band, ...
benefit_flatten <- function(x, prefix = "") {
  out <- list()
  for (key in names(x)) {
    value <- x[[key]]
    name <- paste0(prefix, key)
    if (is.list(value) && is.null(names(value))) {
      for (i in seq_along(value)) {
        out <- c(out, benefit_flatten(stats::setNames(value[i], i), paste0(name, "_")))
      }
    } else if (is.list(value)) {
      out <- c(out, benefit_flatten(value, paste0(name, "_")))
    } else {
      out[name] <- list(value)
    }
  }
  out
}

benefit_question <- list(
  field = "substitution", unit = "certified participant", type = "choice",
  choices = list("none", "full_juice"), code = "substitution",
  question = "Which food, if any, was exchanged?",
  why = "An issued substitution changes the credit.", answer_state = "missing"
)

benefit_outcomes <- list(
  estimated = list(reason_code = "estimated", reason = NULL,
                   reason_params = stats::setNames(list(), character())),
  ineligible = list(reason_code = "income_over_limit",
                    reason = "Income is over the program limit.",
                    reason_params = list(rule = "gross", amount_usd = 4000, limit_usd = 3000)),
  needs_input = list(reason_code = "missing_fact", reason = benefit_question$question,
                     reason_params = list(field = "substitution", question = "substitution"),
                     questions = list(benefit_question)),
  invalid_input = list(reason_code = "invalid_field", reason = "Invalid field: state.",
                       reason_params = list(field = "state")),
  unavailable_rules = list(reason_code = "agency_review_required",
                           reason = "The administering agency must decide this case.",
                           reason_params = list(rule = "review"))
)

# One result as the API reports it; flat rows carry JSON text.
benefit_outcome <- function(benefit, status, structured = FALSE) {
  spec <- benefit_outcomes[[status]]
  resolved <- status %in% c("estimated", "ineligible")
  invalid <- status == "invalid_input"
  cols <- spec_names(benefit_spec()$estimate[[benefit]])
  extras <- setdiff(cols[seq(14L, length.out = length(cols) - 14L)], "estimated_benefit_usd")
  result <- list(status = status, reason_code = spec$reason_code)
  result["reason"] <- list(spec$reason)
  result["reason_params"] <- list(spec$reason_params)
  result["questions"] <- list(spec$questions %||% list())
  result["ruleset_id"] <- list(if (!invalid) "reviewed")
  result$amount_period <- if (benefit == "ga_caps") "weekly" else "monthly"
  result$engine_revision <- "staging-commit"
  result["schedule_sha256"] <- list(if (!invalid) "digest")
  result["withdrawn"] <- list(if (!invalid) FALSE)
  result["policy_references"] <- list(if (resolved) list("https://example.org/policy") else list())
  result["source_ids"] <- list(if (resolved) list("source#child") else list())
  for (key in extras) result[key] <- list(if (resolved) 100)
  result["estimated_benefit_usd"] <- list(
    if (resolved) (if (status == "estimated") 27 else 0)
  )
  if (!structured) {
    for (key in c("reason_params", "questions", "policy_references", "source_ids")) {
      result[[key]] <- as.character(jsonlite::toJSON(result[[key]], auto_unbox = TRUE))
    }
  }
  result
}

# Mimic the API's flat rows: flattened facts padded to the widest row, a
# renamed submitted ruleset_id, then the results.
fake_estimates <- function(benefit, statuses, seen = NULL) {
  function(req) {
    if (!is.null(seen)) seen(req)
    rows <- req$body$data$rows
    columns <- character()
    echoes <- lapply(seq_along(rows), function(i) {
      row <- rows[[i]]
      status <- statuses[[(i - 1L) %% length(statuses) + 1L]]
      echo <- if (status == "invalid_input") {
        if (is_string(row$case_id)) list(case_id = row$case_id) else list()
      } else {
        benefit_flatten(row)
      }
      names(echo)[names(echo) == "ruleset_id"] <- "submitted_ruleset_id"
      columns <<- union(columns, names(echo))
      list(echo = echo, result = benefit_outcome(benefit, status))
    })
    json_response(lapply(echoes, function(e) {
      c(stats::setNames(lapply(columns, function(k) e$echo[[k]]), columns), e$result)
    }))
  }
}

# Cases with one to three household records and optional facts left out.
benefit_varied_cases <- function(case) {
  df <- tibble::tibble(case_id = sprintf("%03d", 0:3))
  for (key in names(case$facts)) {
    value <- case$facts[[key]]
    if (is.list(value)) {
      base <- if (length(value)) value else list(0)
      df[[key]] <- lapply(1:4, function(i) rep(base, i))
    } else {
      column <- rep(value, 4L)
      if (!key %in% c("as_of", "state")) column[3] <- NA
      df[[key]] <- column
    }
  }
  df
}

test_that("the column fixture is shared with the Python package and complete", {
  path <- test_path("fixtures", "benefit-columns.json")
  bytes <- readBin(path, "raw", file.size(path))
  copy <- withr::local_tempfile()
  writeBin(bytes[bytes != as.raw(13L)], copy)
  expect_identical(unname(tools::md5sum(copy)), benefit_columns_md5)
  spec <- benefit_spec()
  programs <- names(benefit_schemas())
  expect_identical(names(spec$estimate), programs)
  expect_identical(names(spec$assessment), programs)
  for (benefit in programs) {
    expect_identical(spec_names(spec$estimate[[benefit]]), benefit_estimate_columns(benefit))
    expect_identical(spec_names(spec$assessment[[benefit]]), benefit_assessment_keys(benefit))
  }
  expect_identical(spec_names(spec$questions), benefit_question_columns)
  expect_identical(spec_names(spec$releases), names(benefit_release_types))
})

test_that("estimates have fixed columns for any input and outcome", {
  local_gcd_state()
  spec <- benefit_spec()
  for (case in fixture_json("benefits.json")) {
    benefit <- case$benefit
    fn <- get(paste0("gcd_", case$wrapper))
    calls <- 0L
    count <- function(req) calls <<- calls + 1L
    outputs <- list()
    for (status in c("estimated", "unavailable_rules", "invalid_input")) {
      httr2::local_mocked_responses(fake_estimates(benefit, status, count))
      outputs[[length(outputs) + 1L]] <- do.call(fn, case$facts)
      outputs[[length(outputs) + 1L]] <- do.call(fn, c(case$facts, ruleset_id = "pinned"))
    }
    httr2::local_mocked_responses(fake_estimates(benefit, names(benefit_outcomes), count))
    cases <- benefit_varied_cases(case)
    batch <- gcd_estimate_benefit(benefit, data = cases)
    outputs <- c(outputs, list(batch, fn(data = cases[2, ])))
    empty <- fn(data = cases[0, ])
    expect_identical(nrow(empty), 0L)
    for (out in c(outputs, list(empty))) {
      expect_benefit_frame(out, spec$estimate[[benefit]])
    }
    expect_identical(batch$case_id, cases$case_id)
    expect_identical(batch$status,
                     c("estimated", "ineligible", "needs_input", "invalid_input"))
    expect_identical(batch$reason_code,
                     c("estimated", "income_over_limit", "missing_fact", "invalid_field"))
    expect_identical(batch$estimated_benefit_usd, c(27, 0, NA, NA))
    expect_identical(jsonlite::fromJSON(batch$questions[[3]])$field, "substitution")
    expect_identical(jsonlite::fromJSON(batch$reason_params[[2]])$limit_usd, 3000L)
    expect_identical(batch$source_ids[[1]], "source#child")
    expect_identical(calls, 8L)
  }
})

test_that("assessments have fixed elements for any outcome", {
  local_gcd_state()
  for (benefit in names(benefit_schemas())) {
    for (status in names(benefit_outcomes)) {
      for (trace in c(FALSE, TRUE)) {
        body <- benefit_outcome(benefit, status, structured = TRUE)
        body$submitted_inputs <- if (status == "invalid_input") {
          list(case_id = "001")
        } else {
          list(state = "GA")
        }
        if (status == "estimated") body$calculation <- list("The credit was $27.")
        if (status == "invalid_input") body$policy_references <- NULL
        if (trace) body$trace <- list(decision = status)
        local_routes(list("/assess" = json_response(body)))
        result <- gcd_assess_benefit(benefit, state = "GA")
        expect_benefit_assessment(result, benefit)
        expect_identical(!is.null(result$trace), trace)
        expect_identical(nrow(result$questions), as.integer(status == "needs_input"))
      }
    }
  }
  expect_identical(result$case_id, NA_character_)
})

test_that("assessments parse questions and reasons and send lang in the body", {
  body <- benefit_outcome("wic_produce", "needs_input", structured = TRUE)
  body$submitted_inputs <- list(case_id = "c1", state = "GA")
  local_routes(list("/wic_produce/assess" = function(req) {
    expect_false(grepl("?", req$url, fixed = TRUE))
    expect_identical(req$body$data,
                     list(case_id = "c1", state = "GA", include_trace = FALSE, lang = "es"))
    json_response(body)
  }))
  result <- gcd_assess_benefit("wic_produce", case_id = "c1", state = "GA", lang = "es")
  expect_identical(result$case_id, "c1")
  expect_identical(result$reason_code, "missing_fact")
  expect_identical(result$reason_params, list(field = "substitution", question = "substitution"))
  expect_identical(result$questions$field, "substitution")
  expect_identical(result$questions$choices[[1]], c("none", "full_juice"))
  expect_identical(result$estimated_benefit_usd, NA_real_)
  expect_identical(result$calculation, character())
})

test_that("all estimators follow the reviewed schema and share the generic request", {
  local_gcd_state()
  cases <- fixture_json("benefits.json")
  requests <- list()
  httr2::local_mocked_responses(function(req) {
    requests[[length(requests) + 1L]] <<- req
    expect_null(req$policies$cache_path)
    expect_false(req$options$followlocation)
    result <- benefit_outcome(case$benefit, "estimated")
    result$estimated_benefit_usd <- case$amount
    json_response(list(c(case$facts, result)))
  })
  for (case in cases) {
    fn <- get(paste0("gcd_", case$wrapper))
    fields <- names(benefit_schemas()[[case$benefit]]$properties)
    expect_setequal(names(formals(fn)), c("...", "data", "lang", fields))
    expect_identical(formals(fn)$lang, "en")
    typed <- do.call(fn, case$facts)
    generic <- do.call(gcd_estimate_benefit, c(list(benefit = case$benefit), case$facts))
    spanish <- do.call(fn, c(case$facts, lang = "es"))
    expect_identical(typed, generic)
    expect_identical(typed, spanish)
    expect_equal(typed$estimated_benefit_usd, case$amount)
    expect_type(typed$estimated_benefit_usd, "double")
    expect_identical(typed$source_ids[[1]], "source#child")
    expect_identical(tail(names(typed), 1L), "estimated_benefit_usd")
    langs <- c("en", "en", "es")
    for (i in 1:3) {
      req <- requests[[length(requests) - 3L + i]]
      expect_identical(req$url, paste0(gcd_base_url, "/benefits/", case$benefit,
                                       "/estimate?lang=", langs[[i]]))
      row <- req$body$data$rows[[1]]
      expect_equal(row[names(case$facts)], case$facts)
    }
  }
  expect_length(requests, 21L)
})

test_that("live input discovery includes nested paths and choices for seven programs", {
  catalog <- jsonlite::fromJSON(system.file("benefits.json", package = "georgiacivicdata"),
                                 simplifyVector = FALSE)
  local_routes(list(
    "/coverage" = function(req) {
      expect_match(req$url, "as_of=2027-01-01")
      expect_match(req$url, "unit_zip=30038")
      expect_match(req$url, "confirmed_dca_schedule=false")
      json_response(list(status = "needs_input", as_of = "2027-01-01", valid_until = NULL,
                         engine_revision = "staging-commit", schedule_sha256 = NULL,
                         withdrawn = NULL))
    },
    "/benefits" = json_response(catalog)
  ))
  benefits <- gcd_benefits()
  expect_identical(benefits$benefit_id, names(benefit_schemas()))
  expect_identical(benefits$has_input_schema, rep(TRUE, 7L))
  caps <- gcd_benefit_inputs("ga_caps")
  i <- match("children[].age_band", caps$field)
  expect_true(caps$required[i])
  expect_true("school" %in% caps$choices[[i]])
  housing <- gcd_benefit_inputs("hcv_tenant_based")
  expect_true("heat_pump" %in% housing$choices[[match("utility_services", housing$field)]])
  wic <- gcd_benefit_inputs("wic_produce")
  expect_true("child" %in% wic$choices[[match("issued_package", wic$field)]])
  expect_true("children[].authorized_weekly_rate" %in% caps$field)
  expect_error(gcd_benefit_inputs("ga_liheap_heating"), class = "gcd_error_unknown_benefit")
  expect_error(gcd_benefit_inputs("missing"), class = "gcd_error_unknown_benefit")
  lookup <- gcd_benefit_coverage("hcv_tenant_based", as.Date("2027-01-01"),
    unit_zip = "30038", confirmed_dca_schedule = FALSE)
  expect_identical(lookup$status, "needs_input")
  expect_identical(lookup$as_of, as.Date("2027-01-01"))
  expect_identical(lookup$valid_until, as.Date(NA))
  expect_identical(lookup$engine_revision, "staging-commit")
  expect_identical(lookup$withdrawn, NA)
})

benefit_release_rows <- list(
  list(benefit_id = "hcv_tenant_based", ruleset_id = "ga-hcv-jan27",
       valid_from = "2027-01-01", valid_until = "2028-01-01", valid_through = "2027-12-31",
       released_at = "2026-12-10 20:14:05.346358+00:00", withdrawn = FALSE,
       schedule_sha256 = "digest-jan", selected_today = FALSE),
  list(benefit_id = "hcv_tenant_based", ruleset_id = "ga-hcv-dec26",
       valid_from = "2026-12-10", valid_until = "2027-01-01", valid_through = "2026-12-31",
       released_at = "2026-12-10 20:13:52.825284+00:00", withdrawn = FALSE,
       schedule_sha256 = "digest-dec", selected_today = TRUE)
)

test_that("releases have fixed columns, with or without rows", {
  spec <- benefit_spec()$releases
  urls <- character()
  rows <- benefit_release_rows
  local_routes(list("/benefits/releases" = function(req) {
    urls <<- c(urls, req$url)
    json_response(list(as_of = "2026-12-11", releases = rows))
  }))
  out <- gcd_benefit_releases("hcv_tenant_based")
  expect_benefit_frame(out, spec)
  expect_identical(out$ruleset_id, c("ga-hcv-jan27", "ga-hcv-dec26"))
  expect_identical(out$selected_today, c(FALSE, TRUE))
  expect_identical(out$valid_through[[2]], as.Date("2026-12-31"))
  expect_identical(format(out$released_at[[1]], "%Y-%m-%d %H:%M:%S"), "2026-12-10 20:14:05")
  rows <- list()
  empty <- gcd_benefit_releases()
  expect_benefit_frame(empty, spec)
  expect_identical(nrow(empty), 0L)
  expect_identical(urls, paste0(gcd_base_url, c("/benefits/releases?benefit_id=hcv_tenant_based",
                                                "/benefits/releases")))
})

test_that("releases reject bad IDs and responses", {
  local_routes(list("/benefits/releases" = json_response(list())))
  expect_error(gcd_benefit_releases("../snap"), class = "gcd_error")
  expect_error(gcd_benefit_releases(), class = "gcd_error_invalid_response")
  local_routes(list("/benefits/releases" = json_response(list(releases = list(1, 2)))))
  expect_error(gcd_benefit_releases(), class = "gcd_error_invalid_response")
})

test_that("assessments preserve false, zero, declined, null and a request for a trace", {
  local_routes(list("/snap/assess" = function(req) {
    expect_false(grepl("?", req$url, fixed = TRUE))
    facts <- req$body$data
    expect_identical(facts$tanf_received, "declined")
    expect_identical(facts$ssi_received, 0)
    expect_false(facts$elderly_or_disabled)
    expect_null(facts$countable_resources)
    expect_true(facts$include_trace)
    expect_identical(facts$lang, "en")
    expect_identical(facts$as_of, "2027-01-01")
    json_response(list(status = "needs_input", estimated_benefit_usd = NULL,
                       questions = list(list(field = "tanf_received")),
                       trace = list(decision = "needs_input")))
  }))
  answer <- gcd_assess_benefit("snap", include_trace = TRUE, as_of = as.Date("2027-01-01"),
    tanf_received = "declined", ssi_received = 0, elderly_or_disabled = FALSE,
    countable_resources = NA_real_)
  expect_benefit_assessment(answer, "snap")
  expect_identical(answer$questions$field, "tanf_received")
  expect_identical(answer$estimated_benefit_usd, NA_real_)
  expect_identical(answer$trace$decision, "needs_input")
})

test_that("batches split at 1,000 rows and keep order without echoed facts", {
  sizes <- integer()
  local_routes(list("/ga_caps/estimate" = function(req) {
    rows <- req$body$data$rows
    sizes <<- c(sizes, length(rows))
    expect_identical(rows[[1]]$state, "GA")
    expect_identical(rows[[1]]$as_of, "2027-01-01")
    expect_length(rows[[1]]$children, if (length(rows) == 1) 2L else 1L)
    json_response(lapply(rows, function(x) {
      status <- if (x$case_id == "00009") "invalid_input" else "estimated"
      out <- benefit_outcome("ga_caps", status)
      out["estimated_benefit_usd"] <- list(if (status == "estimated") 0)
      if (x$case_id != "00001") out$policy_references <- "[]"
      echo <- list(case_id = x$case_id)
      if (length(x$children) == 2L) echo$children_2_age_band <- "school"
      c(echo, out)
    }))
  }))
  ids <- sprintf("%05d", 1:1001)
  cases <- data.frame(case_id = ids, as_of = as.Date("2027-01-01"))
  cases$children <- rep(list(list(list(age_band = "infant"))), 1001)
  cases$children[[1001]][[2]] <- list(age_band = "school")
  out <- gcd_estimate_caps(data = cases, state = "GA")
  expect_identical(sizes, c(1000L, 1L))
  expect_benefit_frame(out, benefit_spec()$estimate$ga_caps)
  expect_false("children_2_age_band" %in% names(out))
  expect_identical(out$case_id, ids)
  expect_identical(out$estimated_benefit_usd[1], 0)
  expect_true(is.na(out$estimated_benefit_usd[9]))
  expect_identical(out$policy_references[[1]], "https://example.org/policy")
  expect_identical(out$policy_references[[1001]], character())
  expect_false(out$withdrawn[[1]])
})

test_that("an empty data frame returns the fixed columns without a request", {
  httr2::local_mocked_responses(function(req) stop("unexpected HTTP request"))
  out <- gcd_estimate_wic(data = data.frame(issued_package = character()), state = "GA")
  expect_benefit_frame(out, benefit_spec()$estimate$wic_produce)
  expect_identical(nrow(gcd_estimate_wic(data = data.frame())), 0L)
  expect_error(gcd_estimate_wic(data = data.frame(name = character())), class = "gcd_error")
  expect_error(gcd_estimate_benefit_csv("wic_produce", data = data.frame(case_id = character())),
               "at least one case")
})

test_that("CSV export requests and verifies the spreadsheet-safe format", {
  csv <- "case_id,estimated_benefit_usd\r\n'-demo,27\r\n"
  safe_reply <- TRUE
  query <- "?lang=en&spreadsheet_safe=true"
  calls <- 0L
  httr2::local_mocked_responses(function(req) {
    calls <<- calls + 1L
    expect_identical(req$headers$Accept, "text/csv")
    expect_identical(req$url, paste0(gcd_base_url, "/benefits/wic_produce/estimate", query))
    expect_identical(req$body$data$rows[[1L]], list(case_id = "-demo", ruleset_id = "reviewed"))
    headers <- list(`Content-Type` = "text/csv; charset=utf-8")
    if (safe_reply) headers[["Content-Disposition"]] <- 'attachment; filename="benefits-spreadsheet.csv"'
    httr2::response(status_code = 200L, headers = headers, body = charToRaw(csv))
  })
  expect_identical(gcd_estimate_benefit_csv("wic_produce", case_id = "-demo",
    ruleset_id = "reviewed", spreadsheet_safe = TRUE), csv)
  safe_reply <- FALSE
  query <- "?lang=es"
  expect_identical(gcd_estimate_benefit_csv("wic_produce", case_id = "-demo",
    ruleset_id = "reviewed", lang = "es"), csv)
  query <- "?lang=en&spreadsheet_safe=true"
  expect_error(gcd_estimate_benefit_csv("wic_produce", case_id = "-demo",
    ruleset_id = "reviewed", spreadsheet_safe = TRUE), class = "gcd_error_invalid_response")
  expect_error(gcd_estimate_benefit_csv("wic_produce", data = data.frame(case_id = 1:1001)),
    "at most 1,000")
  expect_identical(calls, 3L)
})

test_that("generic estimation accepts future fields confirmed by the catalog", {
  local_routes(list(
    "/future/estimate" = json_response(list(c(list(new_key = "yes"),
      benefit_outcome("hcv_tenant_based", "estimated")))),
    "/benefits" = json_response(list(list(benefit_id = "future",
      fact_schema = list(properties = list(new_key = list(type = "string"))))))
  ))
  out <- gcd_estimate_benefit("future", new_key = "yes")
  expect_identical(out$status, "estimated")
  # A program this version does not know gets the shared columns only.
  expect_benefit_frame(out, benefit_spec()$estimate$wic_produce)
})

test_that("invalid inputs are rejected privately before posting", {
  httr2::local_mocked_responses(function(req) stop("unexpected HTTP request"))
  expect_error(gcd_estimate_wic("child"), class = "gcd_error")
  expect_error(gcd_estimate_benefit("snap", "unnamed"), class = "gcd_error")
  expect_error(gcd_estimate_snap(earned_income = 1:3), class = "gcd_error")
  expect_error(gcd_estimate_snap(unit_size = 1.5), class = "gcd_error")
  expect_error(gcd_estimate_wic(as_of = "2027-02-30"), class = "gcd_error")
  expect_error(gcd_estimate_wic(data = list(state = "GA")), class = "gcd_error")
  expect_error(gcd_estimate_wic(data = data.frame(name = "private")), class = "gcd_error")
  expect_error(gcd_estimate_wic(data = data.frame(state = "GA"), state = "GA"),
               class = "gcd_error")
  expect_error(gcd_estimate_caps(children = list(list(name = "private"))), class = "gcd_error")
  expect_error(gcd_estimate_wic(lang = "fr"), class = "gcd_error")
  expect_error(gcd_estimate_wic(lang = NA_character_), class = "gcd_error")
  expect_error(gcd_estimate_benefit("snap", lang = c("en", "es")), class = "gcd_error")
  expect_error(gcd_estimate_benefit_csv("snap", lang = "de"), class = "gcd_error")
  expect_error(gcd_estimate_benefit_csv("snap", spreadsheet_safe = "yes"), class = "gcd_error")
  expect_error(gcd_assess_benefit("snap", lang = "EN"), class = "gcd_error")
  expect_error(gcd_benefit_coverage("../snap", "2027-01-01"), class = "gcd_error")
  expect_error(gcd_benefit_coverage("snap", "2027-01-01", confirmed_dca_schedule = 1),
               class = "gcd_error")
  expect_error(gcd_assess_benefit("snap", include_trace = 1), class = "gcd_error")
  error <- expect_error(gcd_estimate_wic(issued_package = "private"), class = "gcd_error")
  expect_false(grepl("private", conditionMessage(error)))
})

test_that("mismatched cases, malformed results and unsafe error bodies stay private", {
  good <- benefit_outcome("wic_produce", "estimated")
  replies <- list(
    list(),
    list(c(list(case_id = "wrong"), good)),
    list(utils::modifyList(good, list(source_ids = "broken"))),
    list(utils::modifyList(good, list(reason_params = list(rule = "x")))),
    list(utils::modifyList(good, list(estimated_benefit_usd = "27"))),
    list(utils::modifyList(good, list(withdrawn = "no")))
  )
  for (reply in replies) {
    local_routes(list("/wic_produce/estimate" = json_response(reply)))
    expect_error(gcd_estimate_wic(case_id = "001"), class = "gcd_error_invalid_response")
  }
  local_routes(list("/snap/assess" = error_response(422, "BAD", "private")))
  err <- expect_error(gcd_assess_benefit("snap", case_id = "private"), class = "gcd_error")
  expect_false(grepl("private", conditionMessage(err)))
  expect_null(conditionCall(err))
})

test_that("malformed assessments are rejected", {
  bodies <- list(
    list(status = "estimated", estimated_benefit_usd = "27"),
    list(status = "estimated", withdrawn = "no"),
    list(status = "estimated", questions = "[]"),
    list(status = "estimated", trace = list(1, 2)),
    list(status = "estimated", submitted_inputs = list("private")),
    list(status = 1)
  )
  for (body in bodies) {
    local_routes(list("/wic_produce/assess" = json_response(body)))
    expect_error(gcd_assess_benefit("wic_produce", state = "GA"),
                 class = "gcd_error_invalid_response")
  }
})
