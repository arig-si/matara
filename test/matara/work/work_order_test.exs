defmodule Matara.Work.WorkOrderTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.{WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}
  alias Matara.Work.WorkOrder

  @floor_id "0193b6a0-0000-7000-8000-000000000001"
  @revision_id "0193b6a0-0000-7000-8000-000000000002"
  @station_id "0193b6a0-0000-7000-8000-000000000003"
  @user_id "0193b6a0-0000-7000-8000-000000000004"
  @customer_id "0193b6a0-0000-7000-8000-000000000005"
  @work_order_id "wo_01jebk3m6sfx8b6s3w2yq7x0zt"
  @root_id "wi_01jebk3m6sfx8b6s3w2yq7x0zv"

  @params %{"title" => "Delivery", "request" => "Prepare the delivery", "budget_nano" => 100}

  @opts [
    work_order_id: @work_order_id,
    root_work_item_id: @root_id,
    floor_id: @floor_id,
    revision_id: @revision_id,
    station_id: @station_id,
    profile: "fast",
    submitted_by_user_id: @user_id
  ]

  defp rebuild(events), do: Enum.reduce(events, %WorkOrder{}, &WorkOrder.apply_event(&2, &1))

  describe "submit_work_order/3" do
    test "creates and submits the Work Order with its root Work Item" do
      params =
        Map.merge(@params, %{
          "acceptance" => "Shipped",
          "customer_id" => @customer_id,
          "due_on" => "2026-12-31"
        })

      assert {:ok, events} = WorkOrder.submit_work_order(%WorkOrder{}, params, @opts)

      assert events == [
               %WorkOrderCreated{
                 work_order_id: @work_order_id,
                 floor_id: @floor_id,
                 revision_id: @revision_id,
                 customer_id: @customer_id,
                 due_on: ~D[2026-12-31]
               },
               %WorkOrderSubmitted{
                 work_order_id: @work_order_id,
                 submitted_by_user_id: @user_id,
                 root_work_item_id: @root_id
               },
               %WorkItemCreated{
                 work_order_id: @work_order_id,
                 work_item_id: @root_id,
                 parent_id: nil,
                 station_id: @station_id,
                 title: "Delivery",
                 request: "Prepare the delivery",
                 acceptance: "Shipped",
                 profile: "fast",
                 budget_nano: 100
               }
             ]
    end

    test "leaves the optional fields empty" do
      assert {:ok, [created, _submitted, root]} =
               WorkOrder.submit_work_order(%WorkOrder{}, @params, Keyword.delete(@opts, :profile))

      assert %WorkOrderCreated{customer_id: nil, due_on: nil} = created
      assert %WorkItemCreated{acceptance: nil, profile: nil} = root
    end

    test "refuses invalid fields" do
      for {field, value} <- [
            {"title", ""},
            {"request", nil},
            {"budget_nano", 0},
            {"customer_id", "someone"},
            {"due_on", "31/12/2026"}
          ] do
        params = Map.put(@params, field, value)

        assert {:error, %Ecto.Changeset{errors: [{key, _message}]}} =
                 WorkOrder.submit_work_order(%WorkOrder{}, params, @opts)

        assert Atom.to_string(key) == field
      end
    end

    test "refuses a Work Order that already exists" do
      {:ok, events} = WorkOrder.submit_work_order(%WorkOrder{}, @params, @opts)

      assert {:error, :already_submitted} =
               WorkOrder.submit_work_order(rebuild(events), @params, @opts)

      assert {:error, :already_submitted} =
               WorkOrder.submit_work_order(rebuild(Enum.take(events, 1)), @params, @opts)
    end
  end

  describe "apply_event/2" do
    test "rebuilds a submitted Work Order from its events" do
      {:ok, events} = WorkOrder.submit_work_order(%WorkOrder{}, @params, @opts)

      assert %WorkOrder{
               id: @work_order_id,
               state: :submitted,
               floor_id: @floor_id,
               revision_id: @revision_id,
               submitted_by_user_id: @user_id,
               root_work_item_id: @root_id,
               work_items: %{
                 @root_id => %{
                   id: @root_id,
                   parent_id: nil,
                   station_id: @station_id,
                   title: "Delivery",
                   profile: "fast",
                   budget_nano: 100
                 }
               }
             } = rebuild(events)
    end
  end
end
