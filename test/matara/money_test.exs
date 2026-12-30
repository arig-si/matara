defmodule Matara.MoneyTest do
  use ExUnit.Case, async: true

  alias Matara.Money

  @nano_per_dollar 1_000_000_000

  describe "parse/3" do
    test "reads dollars, with or without a sign or a dollar sign" do
      assert Money.parse("1", "Budget") == {:ok, @nano_per_dollar}
      assert Money.parse("$1", "Budget") == {:ok, @nano_per_dollar}
      assert Money.parse("+$1", "Budget") == {:ok, @nano_per_dollar}
      assert Money.parse(" $1.25 ", "Budget") == {:ok, 1_250_000_000}
    end

    test "reads a negative amount when the mode allows it" do
      assert Money.parse("-$1", "Adjustment", :signed) == {:ok, -@nano_per_dollar}
      assert Money.parse("0", "Adjustment", :signed) == {:ok, 0}
    end

    test "requires more than $0 by default" do
      assert Money.parse("0", "Budget") == {:error, "Budget must be more than $0"}
      assert Money.parse("-$1", "Budget") == {:error, "Budget must be more than $0"}
    end

    test "rejects more than two decimal places" do
      message = "Budget must be in dollars and cents, with at most two decimal places"

      assert Money.parse("$1.001", "Budget") == {:error, message}
      assert Money.parse("1.005e0", "Budget") == {:error, message}
    end

    test "rejects what is not a dollar amount" do
      message = "Budget must be a valid dollar amount"

      assert Money.parse("abc", "Budget") == {:error, message}
      assert Money.parse("", "Budget") == {:error, message}
      assert Money.parse("1e999", "Budget") == {:error, message}
    end

    test "accepts the last whole cent in range and rejects the next in either direction" do
      assert Money.parse("9007199.25", "Budget") == {:ok, 9_007_199_250_000_000}
      assert Money.parse("9007199.26", "Budget") == {:error, "Budget is too large"}
      assert Money.parse("-9007199.26", "Change", :signed) == {:error, "Change is too large"}
    end

    test "rejects an amount that does not fit the nanodollar range" do
      assert Money.parse("$9999999999999999999", "Budget") == {:error, "Budget is too large"}
      assert Money.parse("1e40", "Budget") == {:error, "Budget is too large"}
    end

    test "accepts numbers and decimals as well as strings" do
      assert Money.parse(3, "Budget") == {:ok, 3 * @nano_per_dollar}
      assert Money.parse(Decimal.new("0.5"), "Budget") == {:ok, 500_000_000}
    end
  end

  describe "format/1" do
    test "shows dollars and cents" do
      assert Money.format(@nano_per_dollar) == "$1.00"
      assert Money.format(1_234_560_000) == "$1.23"
      assert Money.format(0) == "$0.00"
    end

    test "shows a negative amount with a minus sign" do
      assert Money.format(-@nano_per_dollar) == "-$1.00"
    end

    test "shows less than a cent as <$0.01" do
      assert Money.format(1) == "<$0.01"
      assert Money.format(9_999_999) == "<$0.01"
    end

    test "shows a negative amount that rounds to zero without a sign" do
      assert Money.format(-1) == "$0.00"
    end
  end
end
