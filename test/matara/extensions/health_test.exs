defmodule Matara.Extensions.HealthTest do
  use ExUnit.Case, async: true

  alias Matara.Extensions.Health

  defp up(depends_on), do: {:up, %{hooks: [], events: [], depends_on: depends_on}}
  defp texts(statuses), do: statuses |> Health.faults() |> Enum.map(&elem(&1, 1))
  defp order(statuses), do: statuses |> Health.connected() |> Enum.map(& &1.identifier)

  test "finds no fault in a Hook or Event that is asked for twice" do
    announced = %{
      hooks: ["workbench/prepare", "workbench/prepare"],
      events: ["workbench/destroyed", "workbench/destroyed"],
      depends_on: []
    }

    assert texts(%{"a.example" => {:up, announced}}) == []
  end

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

  test "writes a cycle of three in the direction of its dependencies" do
    statuses = %{
      "a.example" => up(["c.example"]),
      "b.example" => up(["a.example"]),
      "c.example" => up(["b.example"])
    }

    assert texts(statuses) == [
             "Dependency cycle: a.example -> c.example -> b.example -> a.example"
           ]

    assert order(statuses) == ["a.example", "b.example", "c.example"]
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
