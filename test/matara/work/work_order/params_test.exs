defmodule Matara.Work.WorkOrder.ParamsTest do
  use ExUnit.Case, async: true

  import Matara.DataCase, only: [errors_on: 1]

  alias Matara.Work.WorkOrder.Params

  @floor_id Ecto.UUID.generate()
  @attrs %{
    "floor_id" => @floor_id,
    "title" => "Delivery",
    "request" => "Prepare the delivery",
    "budget_nano" => 100
  }

  describe "submit_work_order/1" do
    test "normalizes the input and gives every field" do
      attrs = Map.merge(@attrs, %{"due_on" => "2026-12-31", "budget_nano" => "100"})

      assert {:ok,
              %{
                floor_id: @floor_id,
                revision_id: nil,
                customer_id: nil,
                customer_email: nil,
                due_on: ~D[2026-12-31],
                title: "Delivery",
                request: "Prepare the delivery",
                acceptance: nil,
                profile: nil,
                budget_nano: 100
              }} = Params.submit_work_order(attrs)
    end

    test "requires the floor, title, request and budget" do
      assert {:error, changeset} = Params.submit_work_order(%{})

      assert %{
               floor_id: ["can't be blank"],
               title: ["can't be blank"],
               request: ["can't be blank"],
               budget_nano: ["can't be blank"]
             } = errors_on(changeset)
    end

    test "refuses empty text, malformed values and a budget that is not positive" do
      attrs =
        Map.merge(@attrs, %{
          "floor_id" => "floor",
          "title" => "",
          "due_on" => "tomorrow",
          "budget_nano" => 0
        })

      assert {:error, changeset} = Params.submit_work_order(attrs)

      assert %{
               floor_id: ["is invalid"],
               title: ["can't be blank"],
               due_on: ["is invalid"],
               budget_nano: ["must be greater than 0"]
             } = errors_on(changeset)
    end

    test "limits the length of text" do
      attrs = Map.put(@attrs, "title", String.duplicate("a", 1_001))

      assert {:error, changeset} = Params.submit_work_order(attrs)
      assert %{title: ["must be at most 1000 characters"]} = errors_on(changeset)
    end

    test "takes either a customer email or a customer id" do
      attrs =
        Map.merge(@attrs, %{
          "customer_email" => "customer@example.com",
          "customer_id" => Ecto.UUID.generate()
        })

      assert {:error, changeset} = Params.submit_work_order(attrs)

      assert %{customer_email: ["give either customer_email or customer_id"]} =
               errors_on(changeset)
    end
  end
end
