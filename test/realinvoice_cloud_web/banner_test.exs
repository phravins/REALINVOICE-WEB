defmodule RealinvoiceCloudWeb.BannerTest do
  use ExUnit.Case, async: true

  alias RealinvoiceCloudWeb.Banner

  test "the same person and seed always draw the same banner" do
    assert Banner.svg(42, 0) == Banner.svg(42, 0)
    assert Banner.svg(%{id: 42, banner_seed: 3}) == Banner.svg(42, 3)
  end

  test "different people get different banners" do
    refute Banner.svg(1, 0) == Banner.svg(2, 0)
  end

  test "shuffling the seed draws a new one" do
    refute Banner.svg(1, 0) == Banner.svg(1, 1)
  end

  test "a missing seed is treated as zero" do
    assert Banner.svg(%{id: 9, banner_seed: nil}) == Banner.svg(9, 0)
  end

  test "is a self-contained SVG with a sky and four ridges" do
    svg = Banner.svg(7, 0)

    assert String.starts_with?(svg, "<svg ")
    assert String.ends_with?(svg, "</svg>")
    assert svg =~ ~s(preserveAspectRatio="xMidYMid slice")
    assert length(Regex.scan(~r/<path /, svg)) == 4
    assert svg =~ "<linearGradient"
  end

  test "contains numbers and markup only — no room for user text" do
    svg = Banner.svg(7, 0)

    refute svg =~ "<script"
    refute svg =~ "<text"
    # No inline event handlers (onload=, onclick=, …).
    refute svg =~ ~r/\son\w+=/
  end

  test "the accent colour follows the banner" do
    assert Banner.accent(%{id: 5, banner_seed: 0}) == Banner.accent(%{id: 5, banner_seed: 0})
    assert Banner.accent(%{id: 5}) =~ ~r/^hsl\(\d+, 42%, 40%\)$/
  end
end
