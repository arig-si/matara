defmodule Matara.Execution.PlacementTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Placement
  alias Matara.WorkbenchProviders.Offer

  defp offer(name, labels, capacity), do: %Offer{name: name, labels: labels, capacity: capacity}

  test "chooses an offer that carries every required label with the same value" do
    offers = %{
      "p1" => [
        offer("plain", %{"os" => "linux"}, 2),
        offer("gpu", %{"os" => "linux", "gpu" => "nvidia"}, 1)
      ],
      "p2" => [offer("amd", %{"os" => "linux", "gpu" => "amd"}, 5)]
    }

    assert {:ok, "p1", "gpu"} = Placement.choose(%{"gpu" => "nvidia"}, offers, %{})
  end

  test "prefers the offer with the most capacity left, counting Workbenches in use" do
    offers = %{"p1" => [offer("a", %{}, 3)], "p2" => [offer("b", %{}, 2)]}

    assert {:ok, "p1", "a"} = Placement.choose(%{}, offers, %{})
    assert {:ok, "p2", "b"} = Placement.choose(%{}, offers, %{{"p1", "a"} => 2})
  end

  test "says why nothing fits" do
    assert {:error, "no Workbench Provider offers a Workbench"} = Placement.choose(%{}, %{}, %{})

    offers = %{"p1" => [offer("a", %{"os" => "linux"}, 1)]}

    assert {:error, "no offer carries gpu=nvidia"} =
             Placement.choose(%{"gpu" => "nvidia"}, offers, %{})

    assert {:error, "every offer that carries os=linux is full"} =
             Placement.choose(%{"os" => "linux"}, offers, %{{"p1", "a"} => 1})
  end
end
