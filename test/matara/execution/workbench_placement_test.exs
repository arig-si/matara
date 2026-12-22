defmodule Matara.Execution.WorkbenchPlacementTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.WorkbenchPlacement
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

    assert {:ok, "p1", "gpu"} = WorkbenchPlacement.choose(%{"gpu" => "nvidia"}, offers, %{})
  end

  test "prefers the offer with the most capacity left, counting Workbenches in use" do
    offers = %{"p1" => [offer("a", %{}, 3)], "p2" => [offer("b", %{}, 2)]}

    assert {:ok, "p1", "a"} = WorkbenchPlacement.choose(%{}, offers, %{})
    assert {:ok, "p2", "b"} = WorkbenchPlacement.choose(%{}, offers, %{{"p1", "a"} => 2})
  end

  test "says why nothing fits" do
    assert {:error, "no Workbench Provider offers a Workbench"} =
             WorkbenchPlacement.choose(%{}, %{}, %{})

    offers = %{"p1" => [offer("a", %{"os" => "linux"}, 1)]}

    assert {:error, "no offer carries gpu=nvidia"} =
             WorkbenchPlacement.choose(%{"gpu" => "nvidia"}, offers, %{})

    assert {:error, "every offer that carries os=linux is full"} =
             WorkbenchPlacement.choose(%{"os" => "linux"}, offers, %{{"p1", "a"} => 1})
  end

  describe "select" do
    test "uses only the offers of providers the Floor is granted" do
      offers = %{"p1" => [offer("a", %{}, 1)], "p2" => [offer("b", %{}, 1)]}

      assert {:ok, "p2", "b"} =
               WorkbenchPlacement.select(%{requires: %{}, granted: ["p2"]}, offers, [], %{})

      assert {:error, "no connected Workbench Provider is granted to the Floor"} =
               WorkbenchPlacement.select(%{requires: %{}, granted: ["p3"]}, offers, [], %{})
    end

    test "says when a connected provider has not reported its offers yet" do
      assert {:error, reason} =
               WorkbenchPlacement.select(%{requires: %{}, granted: ["p1"]}, %{}, ["p1"], %{})

      assert reason ==
               "no Workbench Provider offers a Workbench (a connected Workbench Provider has not reported its offers yet)"
    end
  end
end
