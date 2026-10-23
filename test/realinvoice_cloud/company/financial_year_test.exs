defmodule RealinvoiceCloud.Company.FinancialYearTest do
  use ExUnit.Case, async: true

  alias RealinvoiceCloud.Company.FinancialYear

  doctest FinancialYear, import: true

  test "the year turns on 1 April, not 1 January" do
    assert FinancialYear.start_of(~D[2026-03-31]) == ~D[2025-04-01]
    assert FinancialYear.end_of(~D[2026-03-31]) == ~D[2026-03-31]
    assert FinancialYear.start_of(~D[2026-04-01]) == ~D[2026-04-01]
    assert FinancialYear.end_of(~D[2026-04-01]) == ~D[2027-03-31]
    assert FinancialYear.start_of(~D[2027-01-01]) == ~D[2026-04-01]
  end

  test "labels" do
    assert FinancialYear.label(~D[2026-03-31]) == "25-26"
    assert FinancialYear.label(~D[2026-04-01]) == "26-27"
    assert FinancialYear.label(~D[2099-12-31]) == "99-00"
    assert FinancialYear.name(~D[2026-10-07]) == "FY 2026-27"
  end
end
