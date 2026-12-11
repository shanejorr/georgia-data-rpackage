# Synthetic fixtures only. Never point this check at an arbitrary host.
args <- commandArgs(trailingOnly = TRUE)
if (identical(args, "--staging")) {
  origin <- "https://georgia-civic-data-staging.up.railway.app/api/v1"
} else if (length(args) == 1L && grepl("^[0-9]{1,5}$", args) &&
           as.integer(args) %in% 1:65535) {
  origin <- sprintf("http://127.0.0.1:%d/api/v1", as.integer(args))
} else {
  stop("Use Rscript tools/check_benefits.R PORT or --staging", call. = FALSE)
}
# Check the public catalog before transmitting even synthetic estimates.
stopifnot(system2("python3", c("tools/generate_benefits.py", "--check",
                              "--catalog", paste0(origin, "/benefits"))) == 0L)
pkgload::load_all(quiet = TRUE)
local({
  testthat::local_mocked_bindings(
    gcd_base_url = origin,
    .package = "georgiacivicdata"
  )
  cases <- jsonlite::fromJSON("tests/testthat/fixtures/benefits.json", simplifyVector = FALSE)
  spec <- jsonlite::fromJSON("tests/testthat/fixtures/benefit-columns.json",
                             simplifyVector = FALSE)
  spec_names <- function(x) vapply(x, function(pair) pair[[1]], "")
  programs <- gcd_benefits()$benefit_id
  if (!identical(programs, names(spec$estimate))) {
    stop("Update benefit-columns.json in both packages.", call. = FALSE)
  }
  for (case in cases) {
    program <- case$benefit
    stopifnot(program %in% programs)
    columns <- spec_names(spec$estimate[[program]])
    fn <- get(paste0("gcd_", case$wrapper))
    typed <- do.call(fn, case$facts)
    generic <- do.call(gcd_estimate_benefit, c(list(benefit = program), case$facts))
    stopifnot(identical(typed, generic), identical(names(typed), columns))
    # The API's own result columns, after the echoed facts, match the fixture.
    raw <- benefit_post(program, "estimate", list(rows = list(case$facts)), lang = "en")[[1]]
    stopifnot(identical(names(raw)[match("status", names(raw)):length(raw)], columns[-1]))
    single <- do.call(gcd_assess_benefit, c(list(benefit = program), case$facts))
    stopifnot(identical(names(single), spec_names(spec$assessment[[program]])),
              typed$status == "estimated", single$status == "estimated",
              typed$reason_code == "estimated", single$reason_code == "estimated",
              typed$estimated_benefit_usd == case$amount,
              single$estimated_benefit_usd == case$amount,
              identical(typed$source_ids[[1]], single$source_ids))
    message(program, " ", typed$status, " ", typed$estimated_benefit_usd)
  }
  voucher <- list(
    as_of = "2027-01-01", state = "GA", administering_pha = "GA-AH",
    standard_type = "ordinary_current", confirmed_ah_terms = TRUE,
    documented_payment_standard = 1700, documented_ttp = 360, contract_rent = 1400,
    unit_bedrooms = 2, utility_building_type = "multifamily",
    confirmed_utility_schedule = TRUE, utility_services = c("heat_electric", "other_electric")
  )
  housing <- do.call(gcd_estimate_hcv, voucher)
  stopifnot(housing$payment_standard_usd == 1700, housing$utility_allowance_usd == 85,
            housing$estimated_benefit_usd == 1125)
  voucher$utility_services <- "heat_electric"
  stopifnot(do.call(gcd_estimate_hcv, voucher)$utility_allowance_usd == 25)
  ssi <- cases[[which(vapply(cases, function(x) x$benefit == "ssi_federal", logical(1)))]]
  january <- ssi$facts
  dates <- data.frame(as_of = c(ssi$facts$as_of, "2027-01-01"))
  january$as_of <- NULL
  rollover <- do.call(gcd_estimate_ssi, c(list(data = dates), january))
  stopifnot(identical(rollover$estimated_benefit_usd, c(994, 1029)))
  stopifnot("children[].age_band" %in% gcd_benefit_inputs("ga_caps")$field,
            gcd_benefit_coverage("snap", "2027-01-01")$status == "available")
  releases <- gcd_benefit_releases()
  stopifnot(identical(names(releases), spec_names(spec$releases)),
            setequal(releases$benefit_id, programs),
            max(tapply(releases$selected_today, releases$benefit_id, sum)) == 1L,
            inherits(releases$released_at, "POSIXct"), !anyNA(releases$released_at))
  hcv <- gcd_benefit_releases("hcv_tenant_based")
  stopifnot(all(hcv$benefit_id == "hcv_tenant_based"))
  message(nrow(releases), " releases, ", nrow(hcv), " for vouchers.")
  partial <- gcd_assess_benefit("wic_produce", state = "GA", as_of = "2027-01-01",
                                issued_package = "child")
  spanish <- gcd_assess_benefit("wic_produce", state = "GA", as_of = "2027-01-01",
                                issued_package = "child", lang = "es")
  stopifnot(identical(partial$questions$field, "substitution"),
            partial$reason_code == "missing_fact", spanish$reason_code == "missing_fact",
            partial$reason != spanish$reason,
            identical(names(spanish$questions), spec_names(spec$questions)))
  # Household size, missing facts, errors and unavailable rules keep the columns.
  caps <- cases[[which(vapply(cases, function(x) x$benefit == "ga_caps", logical(1)))]]$facts
  child <- caps$children[[2]]
  bad <- utils::modifyList(child, list(age_band = "not_a_band"))
  varied <- data.frame(as_of = c(caps$as_of, caps$as_of, "2028-06-01", caps$as_of, caps$as_of),
                       state = c("GA", "GA", "GA", "FL", "GA"))
  varied$children <- list(list(child), list(child, child, child), list(child), list(child),
                          list(bad))
  others <- caps[setdiff(names(caps), c("as_of", "children", "state"))]
  for (lang in c("en", "es")) {
    mixed <- do.call(gcd_estimate_caps, c(list(data = varied, lang = lang), others))
    stopifnot(identical(names(mixed), spec_names(spec$estimate$ga_caps)),
              identical(mixed$reason_code, c("estimated", "estimated", "no_release_for_date",
                                             "state_not_covered", "invalid_field")))
  }
  mixed <- gcd_estimate_wic(
    data = data.frame(issued_package = c("child", NA, "invalid")),
    state = "GA", as_of = "2027-01-01", substitution = "none"
  )
  stopifnot(identical(mixed$status, c("estimated", "needs_input", "invalid_input")),
            identical(mixed$reason_code, c("estimated", "missing_fact", "invalid_field")),
            all(is.na(mixed$estimated_benefit_usd[2:3])))
  ids <- sprintf("%05d", 1:1001)
  many <- gcd_estimate_wic(data = data.frame(case_id = ids), state = "GA",
                           as_of = as.Date("2027-01-01"), issued_package = "child",
                           ruleset_id = partial$ruleset_id, substitution = "none")
  stopifnot(identical(many$case_id, ids), all(many$estimated_benefit_usd == 27))
  message("Verified 1,001 ordered rows and a pinned follow-up.")
})
