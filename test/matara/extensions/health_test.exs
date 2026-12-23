defmodule Matara.Extensions.HealthTest do
  use ExUnit.Case, async: true

  alias Matara.Extensions.Health

  defp up(depends_on), do: {:up, %{hooks: [], events: [], depends_on: depends_on}}
  defp texts(statuses), do: statuses |> Health.faults() |> Enum.map(&elem(&1, 1))
  defp order(statuses), do: statuses |> Health.connected() |> Enum.map(& &1.identifier)

  test "writes a dependency cycle once, from its first identifier" do
    statuses = %{
      "com.example.clone" => up(["si.arig.matara.github"]),
      "si.arig.matara.github" => up(["com.example.clone"])
    }

    assert texts(statuses) == [
             "Dependency cycle: com.example.clone -> si.arig.matara.github -> com.example.clone"
           ]

    assert order(statuses) == ["com.example.clone", "si.arig.matara.github"]
  end

  test "finds no fault in a registered dependency that is not connected, beyond its own" do
    statuses = %{"a.example" => up(["b.example"]), "b.example" => :down}

    assert texts(statuses) == ["Extension b.example is unavailable"]
  end

  test "orders by dependencies and then by identifier" do
    statuses = %{
      "a.example" => up(["c.example"]),
      "b.example" => up([]),
      "c.example" => up([]),
      "d.example" => :down
    }

    assert order(statuses) == ["b.example", "c.example", "a.example"]
  end
end
