"""Generate benefit-specific client functions from the public GET /benefits snapshot."""

from __future__ import annotations

import argparse
import json
import textwrap
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROGRAMS = {
    "wic_produce": ("wic", "WIC Produce Credit"),
    "snap": ("snap", "SNAP Allotment"),
    "ssi_federal": ("ssi", "Federal SSI Payment"),
    "hcv_tenant_based": ("hcv", "Tenant-Based Housing Voucher Assistance"),
    "ga_tanf": ("tanf", "Georgia TANF Cash Grant"),
    "ga_grg_monthly": ("grg", "Georgia Grandparent Supplement"),
    "ga_caps": ("caps", "Georgia CAPS Child Care Scholarship"),
}
# Program amounts reported before estimated_benefit_usd (benefit_result_columns).
RESULT_COLUMNS = {
    "hcv_tenant_based": (
        "payment_standard_usd", "utility_allowance_usd", "owner_payment_usd",
        "utility_reimbursement_usd",
    ),
}
HELP = {
    "as_of": "Georgia benefit date, either a date or YYYY-MM-DD, starting 2026-12-10.",
    "case_id": "Optional opaque string for matching results to cases. Avoid personal identifiers.",
    "state": "State code. Use GA for Georgia.",
    "ruleset_id": "Optional release ID returned by coverage or an earlier assessment.",
    "issued_package": "Category on the certified participant's issued food package.",
    "issuance_period": "Period covered by the issuance. The API assumes a full month if omitted.",
    "substitution": "Food exchanged for produce credit. Use none only when confirmed.",
    "second_payment_month": "For a second payment month supply the preceding month's budget.",
    "administering_pha": "Authority after portability, such as GA-DCA or GA-HADC.",
    "confirmed_hadc_jurisdiction": "Has HADC confirmed that it serves the proposed unit?",
    "confirmed_dca_schedule": "Has DCA confirmed the December 2026 lookup applies to this tenancy?",
    "unit_zip": "Proposed unit's five-digit ZIP as text.",
    "unit_county": "Georgia county of the proposed unit. Required for ambiguous ZIP codes.",
    "voucher_bedrooms": "Bedroom count authorized by the voucher.",
    "unit_bedrooms": "Bedroom count in the proposed unit.",
    "standard_type": "Payment standard that the administering authority applies.",
    "lease_stage": "Stage of this tenancy.",
    "contract_rent": "Monthly contract rent in dollars.",
    "documented_utility_allowance": "Monthly utility allowance in dollars verified by the agency.",
    "monthly_income": "Monthly income before adjustments, in dollars.",
    "monthly_adjusted_income": "Monthly adjusted income in dollars.",
    "applicable_minimum_rent": "Minimum rent in dollars after any hardship exemption.",
    "designated_welfare_rent": "Monthly designated welfare rent after reductions, including zero.",
    "documented_ttp": "Monthly total tenant payment in dollars. Omit to supply its components.",
    "budget_size": "Number of people in the DFCS grandparent income budget.",
    "monthly_income_excluding_tanf": "Countable monthly family income in dollars excluding TANF.",
    "grandparent_caretaker": "Is the applicant caring for a grandchild?",
    "caregiver_age": "Age of the grandparent in years.",
    "dfcs_grg_disability": "Does DFCS recognize the caregiver's qualifying disability?",
    "qualifying_spouse_in_au": "Does a resident spouse meet the program's qualification rules?",
    "foster_care_or_per_diem": "Does the caregiver participate in foster care or receive per diem?",
    "children": "One record for each child, including residence, parent presence and TANF status.",
    "ongoing_month": "Is this an ongoing TANF payment month?",
}


def schema_for(item):
    # A program without a published fact schema takes only the common envelope.
    return item["fact_schema"] or {
        "properties": {
            field: {"type": "string", **({"format": "date"} if field == "as_of" else {})}
            for field in ("as_of", "state", "case_id", "ruleset_id")
        }
    }


def variants(node, schema):
    for item in node.get("anyOf", [node]):
        if "$ref" in item:
            item = schema["$defs"][item["$ref"].split("/")[-1]]
        if item["type"] != "null":
            yield item


def description(name, node, schema):
    text = node.get("description") or HELP[name]
    text = text.replace("\u2019", "'").replace("\u201c", '"').replace("\u201d", '"')
    options = []
    for part in variants(node, schema):
        options.extend(part.get("enum", []))
        detail = part.get("items", part)
        if "items" in part:
            options.extend(detail.get("enum", []))
        for obj in variants(detail, schema):
            if "properties" in obj:
                text += " Record fields include " + ", ".join(obj["properties"]) + "."
    if options:
        text += " Choices include " + ", ".join(map(str, options)) + "."
    return " ".join(text.split())


def fields(schema):
    keys = ["as_of", "state", "case_id", "ruleset_id"]
    return {k: schema["properties"][k] for k in dict.fromkeys([*keys, *schema["properties"]])}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Detect stale generated files.")
    parser.add_argument("--catalog", help="Compare a saved GET /benefits JSON file or URL.")
    args = parser.parse_args()
    items = json.loads(SNAPSHOT.read_bytes())
    if args.catalog:
        if args.catalog.startswith(("http://", "https://")):
            with urllib.request.urlopen(args.catalog, timeout=30) as response:
                latest = json.load(response)
        else:
            latest = json.loads(Path(args.catalog).read_bytes())
        actual = {i["benefit_id"]: i["fact_schema"] for i in latest}
        expected = {i["benefit_id"]: i["fact_schema"] for i in items}
        if actual != expected:
            raise SystemExit("Calculator inputs changed. Review the new catalog before regenerating.")
    if set(PROGRAMS) != {i["benefit_id"] for i in items}:
        raise SystemExit("Review the program names and add the missing wrapper mapping.")
    source = render(items)
    if args.check:
        if source != TARGET.read_text(encoding="ascii"):
            raise SystemExit("Run tools/generate_benefits.py and commit the generated file.")
    else:
        TARGET.write_text(source, encoding="ascii")


SNAPSHOT = ROOT / "inst/benefits.json"
TARGET = ROOT / "R/benefit-estimates.R"


def kind(node, schema):
    part = next(variants(node, schema))
    if part.get("format") == "date":
        return "Date or character"
    if part["type"] == "array" and "$ref" not in part["items"]:
        if part["items"].get("type") == "string":
            return "Character vector or list"
        return "Numeric vector or list"
    return {
        "string": "Character", "number": "Numeric or decimal text", "boolean": "Logical",
        "array": "List of named lists", "object": "Named list", "integer": "Whole number",
    }[part["type"]]


def r_value(value, indent="  "):
    if isinstance(value, (list, dict)):
        if not value:
            return "list()"
        entries = value.items() if isinstance(value, dict) else [(None, v) for v in value]
        parts = [(f"{k} = " if k else "") + r_value(v, indent + "  ") for k, v in entries]
        inner = (",\n" + indent + "  ").join(parts)
        return f"list(\n{indent}  {inner}\n{indent})"
    if isinstance(value, bool):
        return str(value).upper()
    return "NULL" if value is None else json.dumps(value)


def example(short, facts):
    args = ",\n".join(f"  {k} = {r_value(v)}" for k, v in facts.items())
    call = f"result <- gcd_estimate_{short}(\n{args}\n)"
    return ["#' " + line for line in call.splitlines()] + [
        """#' result[c("status", "estimated_benefit_usd")]"""
    ]


def render(items):
    cases = json.loads((ROOT / "tests/testthat/fixtures/benefits.json").read_bytes())
    examples = {case["benefit"]: case["facts"] for case in cases}
    lines = ["# Generated by tools/generate_benefits.py. Edit the generator."]
    for item in items:
        program = item["benefit_id"]
        short, title = PROGRAMS[program]
        schema = schema_for(item)
        props = fields(schema)
        lines += [
            "", f"#' Estimate the {item['amount_period'].title()} {title}", "#'",
            f"#' A typed shortcut for [gcd_estimate_benefit()] using \x60{program}\x60.",
            "#' Use [gcd_assess_benefit()] for questions about a partial case.",
        ]
        lines += [
            "#'", "#' @param ... Reserved. Supply all arguments by their exact names.",
            "#' @param data Optional data frame with one row per case. Named facts",
            "#'   apply to all rows and cannot duplicate columns.",
        ]
        for k, v in props.items():
            text = f"@param {k} {kind(v, schema)}. {description(k, v, schema)}"
            lines += ["#' " + line for line in textwrap.wrap(text, 76, subsequent_indent="  ", break_on_hyphens=False)]
        names = [
            "case_id", "status", "reason_code", "reason", "reason_params", "questions",
            "ruleset_id", "amount_period", "engine_revision", "schedule_sha256", "withdrawn",
            "policy_references", "source_ids", *RESULT_COLUMNS.get(program, ()),
        ]
        returns = (
            "@returns A tibble with one row per case, in order, with the same columns and "
            "types on every call: " + ", ".join(f"\x60{n}\x60" for n in names)
            + " and \x60estimated_benefit_usd\x60. Submitted facts are not repeated. A missing "
            "amount is unresolved: use [gcd_assess_benefit()] for the next question. See "
            "[gcd_estimate_benefit()] for the full contract."
        )
        lines += [
            '#\' @param lang \x60"en"\x60 (the default) or \x60"es"\x60: the language of the reason',
            "#'   and question text. Codes and amounts do not change.",
            *["#' " + line for line in textwrap.wrap(returns, 76, subsequent_indent="  ", break_on_hyphens=False)],
            "#' @family benefits", "#' @export", "#' @examplesIf interactive()",
            *example(short, examples[program]),
            f"gcd_estimate_{short} <- function(..., data = NULL,",
            ",\n".join(f"    {k} = NULL" for k in props) + ",\n    lang = \"en\") {",
            '  if (...length()) benefit_error("Supply only exact, named benefit arguments.")',
            "  facts <- compact(list(",
            ",\n".join(f"    {k} = {k}" for k in props),
            "  ))",
            f'  estimate_cases("{program}", facts, data, typed = TRUE, lang = lang)', "}",
        ]
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    main()
