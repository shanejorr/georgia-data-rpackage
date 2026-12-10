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
  stopifnot(all(vapply(cases, function(x) x$benefit, "") %in% gcd_benefits()$benefit_id))
  for (case in cases) {
    program <- case$benefit
    fn <- get(paste0("gcd_", case$wrapper))
    typed <- do.call(fn, case$facts)
    generic <- do.call(gcd_estimate_benefit, c(list(benefit = program), case$facts))
    single <- do.call(gcd_assess_benefit, c(list(benefit = program), case$facts))
    stopifnot(identical(typed, generic), typed$status == single$status)
    if (is.null(case$amount)) {
      stopifnot(typed$status == "unavailable_rules", is.na(typed$estimated_benefit_usd))
    } else {
      stopifnot(typed$status == "estimated", typed$estimated_benefit_usd == case$amount,
                single$estimated_benefit_usd == case$amount,
                identical(typed$source_ids[[1]], unlist(single$source_ids)))
    }
    message(program, " ", typed$status)
  }
  housing <- gcd_estimate_hcv(
    as_of = "2027-01-01", state = "GA", administering_pha = "GA-AH",
    standard_type = "ordinary_current", confirmed_ah_terms = TRUE,
    documented_payment_standard = 1700, documented_ttp = 360, contract_rent = 1400,
    unit_bedrooms = 2, utility_building_type = "multifamily",
    confirmed_utility_schedule = TRUE, utility_services = c("heat_electric", "other_electric")
  )
  stopifnot(housing$payment_standard_usd == 1700, housing$utility_allowance_usd == 85,
            housing$estimated_benefit_usd == 1125)
  ssi <- cases[[which(vapply(cases, function(x) x$benefit == "ssi_federal", logical(1)))]]
  january <- ssi$facts
  january$as_of <- "2027-01-01"
  dates <- data.frame(as_of = c(ssi$facts$as_of, january$as_of))
  january$as_of <- NULL
  rollover <- do.call(gcd_estimate_ssi, c(list(data = dates), january))
  stopifnot(identical(rollover$estimated_benefit_usd, c(994, 1029)))
  stopifnot("children[].age_band" %in% gcd_benefit_inputs("ga_caps")$field,
            gcd_benefit_coverage("snap", "2027-01-01")$status == "available")
  partial <- gcd_assess_benefit("wic_produce", state = "GA", as_of = "2027-01-01",
                                issued_package = "child")
  stopifnot(partial$questions[[1]]$field == "substitution")
  mixed <- gcd_estimate_wic(
    data = data.frame(issued_package = c("child", NA, "invalid")),
    state = "GA", as_of = "2027-01-01", substitution = "none"
  )
  stopifnot(identical(mixed$status, c("estimated", "needs_input", "invalid_input")),
            all(is.na(mixed$estimated_benefit_usd[2:3])))
  ids <- sprintf("%05d", 1:1001)
  many <- gcd_estimate_wic(data = data.frame(case_id = ids), state = "GA",
                           as_of = as.Date("2027-01-01"), issued_package = "child",
                           ruleset_id = partial$ruleset_id, substitution = "none")
  stopifnot(identical(many$case_id, ids), all(many$estimated_benefit_usd == 27))
  message("Verified 1,001 ordered rows and a pinned follow-up.")
})
