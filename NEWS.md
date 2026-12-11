# georgiacivicdata (development version)

* Added Georgia benefit estimates for seven programs: the WIC produce
  credit, SNAP, federal SSI, tenant-based housing vouchers, Georgia TANF,
  the grandparent supplement and CAPS child care scholarships. Typed
  shortcuts (`gcd_estimate_wic()` and the others) and the generic
  `gcd_estimate_benefit()` accept one case or a data frame, split requests
  at 1,000 rows and preserve order. `gcd_assess_benefit()` returns the next
  question for a partial case. `gcd_benefits()`, `gcd_benefit_inputs()`,
  `gcd_benefit_coverage()` and `gcd_benefit_releases()` find programs,
  their inputs, their coverage and their dated rule releases.
  `gcd_estimate_benefit_csv()` returns the API's raw or spreadsheet-safe
  CSV. Results are estimates, not eligibility decisions. See
  `vignette("benefits")` for worked examples.
* Each benefit's estimates have fixed columns, in a fixed order and with
  fixed types, whatever the household size, missing facts or outcome, and
  an empty data frame returns them too. Submitted facts are not repeated.
  Assessments have fixed elements. The R and Python packages share the
  list of columns.
* Results carry the API's `reason_code` and `reason_params` beside the
  `reason` text, and `lang = "es"` returns the text in Spanish.

# georgiacivicdata 0.1.0

* Initial CRAN submission.

## Features

* Find data: `gcd_datasets()` lists the catalog and `gcd_search()` ranks
  datasets from plain words, in English or Spanish.
* Understand a dataset: `gcd_describe()` (with a readable print method),
  `gcd_columns()` and `gcd_contract()`. `gcd_columns()` lists the joined
  name columns `gcd_rows()` returns by default (`labels = TRUE`), each
  after its code with `role` `"label"`.
* Get data: `gcd_rows()` returns typed tibbles with place names beside
  codes, every category the filters don't exclude, the API's advisories as
  messages, and a `gcd_meta` attribute; large results download in full as
  CSV. `gcd_values()` lists the category combinations a filter covers.
* Lookup tables: `gcd_dimension()` returns districts, schools, counties,
  tracts, block groups and demographic groups.
* Places by name: `district`, `school` and `county` arguments match names
  exactly (ignoring case, accents and a trailing "County", and including
  former names) and stop with candidates when a name is ambiguous.
* Geography: `gcd_school_zones()`, `gcd_district_boundaries()`,
  `gcd_school_zone_status()` and `gcd_school_zone_coverage()`, as 'sf'
  objects or plain tibbles.
* `gcd_locate()` finds the county, tract, block group, school district and
  zoned schools for points, or for addresses geocoded locally with the U.S.
  Census batch geocoder (addresses never reach the Georgia Civic Data API).
* Utilities: `gcd_meta()`, `gcd_citation()` and `gcd_cache_clear()`, with an
  opt-in disk cache of row downloads that revalidates with the server's
  `ETag`.
