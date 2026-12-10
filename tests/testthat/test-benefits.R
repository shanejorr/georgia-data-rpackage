benefit_example <- function(amount = 27, status = "estimated", ...) {
  list(status = status, amount_period = "monthly", reason = NULL,
       ruleset_id = "reviewed", source_ids = '["source#child"]',
       estimated_benefit_usd = amount, ...)
}

test_that("all estimators follow the reviewed schema and share the generic request", {
  local_gcd_state()
  cases <- fixture_json("benefits.json")
  requests <- list()
  httr2::local_mocked_responses(function(req) {
    requests[[length(requests) + 1L]] <<- req
    expect_null(req$policies$cache_path)
    expect_false(req$options$followlocation)
    if (is.null(case$amount)) {
      json_response(list(benefit_example(NULL, "unavailable_rules")))
    } else {
      json_response(list(benefit_example(case$amount)))
    }
  })
  for (case in cases) {
    fn <- get(paste0("gcd_", case$wrapper))
    fields <- names(benefit_schemas()[[case$benefit]]$properties) %||%
      c("as_of", "state", "case_id", "ruleset_id")
    expect_setequal(names(formals(fn)), c("...", "data", fields))
    typed <- do.call(fn, case$facts)
    generic <- do.call(gcd_estimate_benefit, c(list(benefit = case$benefit), case$facts))
    expect_identical(typed, generic)
    expect_equal(typed$estimated_benefit_usd, case$amount %||% NA_real_)
    expect_type(typed$estimated_benefit_usd, "double")
    expect_identical(typed$source_ids[[1]], "source#child")
    expect_identical(tail(names(typed), 1L), "estimated_benefit_usd")
    for (req in tail(requests, 2L)) {
      expect_identical(req$url, paste0(gcd_base_url, "/benefits/", case$benefit, "/estimate"))
      row <- req$body$data$rows[[1]]
      expect_equal(row[names(case$facts)], case$facts)
    }
  }
  expect_length(requests, 18L)
})

test_that("live input discovery includes nested paths, choices and LIHEAP facts", {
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
  expect_identical(gcd_benefits()$has_input_schema, rep(TRUE, 9L))
  caps <- gcd_benefit_inputs("ga_caps")
  i <- match("children[].age_band", caps$field)
  expect_true(caps$required[i])
  expect_true("school" %in% caps$choices[[i]])
  housing <- gcd_benefit_inputs("hcv_tenant_based")
  expect_true("heat_pump" %in% housing$choices[[match("utility_services", housing$field)]])
  wic <- gcd_benefit_inputs("wic_produce")
  expect_true("child" %in% wic$choices[[match("issued_package", wic$field)]])
  expect_true("children[].authorized_weekly_rate" %in% caps$field)
  expect_true("previous_component_payment" %in% gcd_benefit_inputs("ga_liheap_heating")$field)
  expect_error(gcd_benefit_inputs("missing"), class = "gcd_error_unknown_benefit")
  lookup <- gcd_benefit_coverage("hcv_tenant_based", as.Date("2027-01-01"),
    unit_zip = "30038", confirmed_dca_schedule = FALSE)
  expect_identical(lookup$status, "needs_input")
  expect_identical(lookup$as_of, as.Date("2027-01-01"))
  expect_identical(lookup$valid_until, as.Date(NA))
  expect_identical(lookup$engine_revision, "staging-commit")
  expect_identical(lookup$withdrawn, NA)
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
    expect_identical(facts$as_of, "2027-01-01")
    json_response(list(status = "needs_input", estimated_benefit_usd = NULL,
                       questions = list(list(field = "tanf_received"))))
  }))
  answer <- gcd_assess_benefit("snap", include_trace = TRUE, as_of = as.Date("2027-01-01"),
    tanf_received = "declined", ssi_received = 0, elderly_or_disabled = FALSE,
    countable_resources = NA_real_)
  expect_identical(answer$questions[[1]]$field, "tanf_received")
  expect_null(answer$estimated_benefit_usd)
})

test_that("batches combine different columns and preserve order and missing amounts", {
  sizes <- integer()
  local_routes(list("/ga_caps/estimate" = function(req) {
    rows <- req$body$data$rows
    sizes <<- c(sizes, length(rows))
    expect_identical(rows[[1]]$state, "GA")
    expect_identical(rows[[1]]$as_of, "2027-01-01")
    expect_length(rows[[1]]$children, if (length(rows) == 1) 2L else 1L)
    json_response(lapply(rows, function(x) {
      if (x$case_id == "00009") return(benefit_example(NULL, "invalid_input", case_id = x$case_id))
      out <- benefit_example(0, case_id = x$case_id, engine_revision = "staging-commit",
        schedule_sha256 = "example-digest", withdrawn = FALSE,
        policy_references = if (x$case_id == "00001") '["https://example.org/policy"]' else "[]")
      if (length(x$children) == 2L) out$children_2_age_band <- "school"
      out
    }))
  }))
  ids <- sprintf("%05d", 1:1001)
  cases <- data.frame(case_id = ids, as_of = as.Date("2027-01-01"))
  cases$children <- rep(list(list(list(age_band = "infant"))), 1001)
  cases$children[[1001]][[2]] <- list(age_band = "school")
  out <- gcd_estimate_caps(data = cases, state = "GA")
  expect_identical(sizes, c(1000L, 1L))
  expect_identical(out$case_id, ids)
  expect_identical(out$estimated_benefit_usd[1], 0)
  expect_true(is.na(out$estimated_benefit_usd[9]))
  expect_identical(out$children_2_age_band[1001], "school")
  expect_identical(out$policy_references[[1]], "https://example.org/policy")
  expect_identical(out$policy_references[[1001]], character())
  expect_false(out$withdrawn[[1]])
  expect_identical(tail(names(out), 1), "estimated_benefit_usd")
})

test_that("CSV export requests and verifies the spreadsheet-safe format", {
  csv <- "case_id,estimated_benefit_usd\r\n'-demo,27\r\n"
  safe_reply <- TRUE
  send_safe <- TRUE
  calls <- 0L
  httr2::local_mocked_responses(function(req) {
    calls <<- calls + 1L
    expect_identical(req$headers$Accept, "text/csv")
    expect_identical(grepl("spreadsheet_safe=true", req$url, fixed = TRUE), send_safe)
    expect_identical(req$body$data$rows[[1L]], list(case_id = "-demo", ruleset_id = "reviewed"))
    headers <- list(`Content-Type` = "text/csv; charset=utf-8")
    if (safe_reply) headers[["Content-Disposition"]] <- 'attachment; filename="benefits-spreadsheet.csv"'
    httr2::response(status_code = 200L, headers = headers, body = charToRaw(csv))
  })
  expect_identical(gcd_estimate_benefit_csv("wic_produce", case_id = "-demo",
    ruleset_id = "reviewed", spreadsheet_safe = TRUE), csv)
  safe_reply <- FALSE
  send_safe <- FALSE
  expect_identical(gcd_estimate_benefit_csv("wic_produce", case_id = "-demo",
    ruleset_id = "reviewed"), csv)
  send_safe <- TRUE
  expect_error(gcd_estimate_benefit_csv("wic_produce", case_id = "-demo",
    ruleset_id = "reviewed", spreadsheet_safe = TRUE), class = "gcd_error_invalid_response")
  expect_error(gcd_estimate_benefit_csv("wic_produce", data = data.frame(case_id = 1:1001)),
    "at most 1,000")
  expect_identical(calls, 3L)
})

test_that("generic estimation accepts future fields confirmed by the catalog", {
  local_routes(list(
    "/future/estimate" = json_response(list(benefit_example())),
    "/benefits" = json_response(list(list(benefit_id = "future",
      fact_schema = list(properties = list(new_key = list(type = "string"))))))
  ))
  expect_identical(gcd_estimate_benefit("future", new_key = "yes")$status, "estimated")
})

test_that("invalid inputs are rejected privately before posting", {
  httr2::local_mocked_responses(function(req) stop("unexpected HTTP request"))
  expect_error(gcd_estimate_wic("child"), class = "gcd_error")
  expect_error(gcd_estimate_benefit("snap", "unnamed"), class = "gcd_error")
  expect_error(gcd_estimate_snap(earned_income = 1:3), class = "gcd_error")
  expect_error(gcd_estimate_snap(unit_size = 1.5), class = "gcd_error")
  expect_error(gcd_estimate_wic(as_of = "2027-02-30"), class = "gcd_error")
  expect_error(gcd_estimate_wic(data = data.frame()), class = "gcd_error")
  expect_error(gcd_estimate_wic(data = data.frame(name = "private")), class = "gcd_error")
  expect_error(gcd_estimate_wic(data = data.frame(state = "GA"), state = "GA"),
               class = "gcd_error")
  expect_error(gcd_estimate_caps(children = list(list(name = "private"))), class = "gcd_error")
  expect_error(gcd_benefit_coverage("../snap", "2027-01-01"), class = "gcd_error")
  expect_error(gcd_benefit_coverage("snap", "2027-01-01", confirmed_dca_schedule = 1),
               class = "gcd_error")
  expect_error(gcd_assess_benefit("snap", include_trace = 1), class = "gcd_error")
  error <- expect_error(gcd_estimate_wic(issued_package = "private"), class = "gcd_error")
  expect_false(grepl("private", conditionMessage(error)))
})

test_that("mismatched cases and unsafe HTTP error bodies stay private", {
  local_routes(list(
    "/wic_produce/estimate" = json_response(list(benefit_example(case_id = "wrong"))),
    "/snap/assess" = error_response(422, "BAD", "private")
  ))
  expect_error(gcd_estimate_wic(case_id = "001"), class = "gcd_error_invalid_response")
  err <- expect_error(gcd_assess_benefit("snap", case_id = "private"), class = "gcd_error")
  expect_false(grepl("private", conditionMessage(err)))
  expect_null(conditionCall(err))
})
