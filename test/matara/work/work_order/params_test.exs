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

  describe "the handoff and review actions" do
    test "take their text" do
      assert {:ok, %{understanding: "I will deliver"}} =
               Params.commit_work_item(%{"understanding" => "I will deliver"})

      assert {:ok, %{reasons: "Which address?"}} =
               Params.push_back_work_item(%{"reasons" => "Which address?"})

      assert {:ok, %{result: "Delivered"}} = Params.return_work_item(%{"result" => "Delivered"})
      assert {:ok, %{reason: "Wrong door"}} = Params.reject_work_item(%{"reason" => "Wrong door"})
      assert {:ok, %{}} = Params.accept_work_item(%{})
    end

    test "require text that is not blank" do
      for {fun, field, message} <- [
            {:commit_work_item, :understanding, "must not be empty"},
            {:push_back_work_item, :reasons, "must not be empty"},
            {:amend_work_item, :reply, "must not be empty"},
            {:reject_work_item, :reason, "must say what the supplier should change"}
          ] do
        for attrs <- [%{}, %{to_string(field) => " "}] do
          assert {:error, changeset} = apply(Params, fun, [attrs])
          assert %{^field => [^message]} = errors_on(changeset)
        end
      end
    end

    test "require a result that is not empty" do
      for attrs <- [%{}, %{"result" => ""}] do
        assert {:error, changeset} = Params.return_work_item(attrs)
        assert %{result: ["can't be blank"]} = errors_on(changeset)
      end
    end

    test "limit the length of text" do
      long = String.duplicate("a", 100_001)

      assert {:error, changeset} = Params.commit_work_item(%{"understanding" => long})
      assert %{understanding: ["must be at most 100000 characters"]} = errors_on(changeset)
    end
  end

  describe "amend_work_item/1" do
    test "gives every field, nil when not given" do
      assert {:ok, %{reply: "Home", title: nil, request: nil, acceptance: ""}} =
               Params.amend_work_item(%{"reply" => "Home", "acceptance" => ""})
    end

    test "refuses an empty title or request and limits the title" do
      assert {:error, changeset} =
               Params.amend_work_item(%{"reply" => "Home", "title" => "", "request" => ""})

      assert %{title: ["can't be blank"], request: ["can't be blank"]} = errors_on(changeset)

      assert {:error, changeset} =
               Params.amend_work_item(%{
                 "reply" => "Home",
                 "title" => String.duplicate("a", 1_001)
               })

      assert %{title: ["must be at most 1000 characters"]} = errors_on(changeset)
    end
  end

  describe "create_child_work_item/1" do
    @child %{"title" => "Packing", "request" => "Pack the delivery", "budget_nano" => 40}

    test "gives every field and takes the target by name or by id" do
      station_id = Ecto.UUID.generate()

      assert {:ok,
              %{
                title: "Packing",
                request: "Pack the delivery",
                acceptance: nil,
                profile: nil,
                budget_nano: 40,
                supplier: "packer",
                supplying_station_id: nil
              }} = Params.create_child_work_item(Map.put(@child, "supplier", "packer"))

      assert {:ok, %{supplier: nil, supplying_station_id: ^station_id}} =
               Params.create_child_work_item(Map.put(@child, "supplying_station_id", station_id))
    end

    test "requires one target" do
      assert {:error, changeset} = Params.create_child_work_item(@child)
      assert %{supplying_station_id: ["can't be blank"]} = errors_on(changeset)

      both =
        Map.merge(@child, %{
          "supplier" => "packer",
          "supplying_station_id" => Ecto.UUID.generate()
        })

      assert {:error, changeset} = Params.create_child_work_item(both)
      assert %{supplier: ["give either supplier or supplying_station_id"]} = errors_on(changeset)

      for attrs <- [%{"supplier" => ""}, %{"supplier" => String.duplicate("a", 65)}] do
        assert {:error, changeset} = Params.create_child_work_item(Map.merge(@child, attrs))
        assert %{supplier: [_message]} = errors_on(changeset)
      end

      assert {:error, changeset} =
               Params.create_child_work_item(Map.put(@child, "supplying_station_id", "x"))

      assert %{supplying_station_id: ["is invalid"]} = errors_on(changeset)
    end

    test "requires the title, request and a positive budget" do
      attrs = %{"supplier" => "packer", "title" => "", "budget_nano" => 0}
      assert {:error, changeset} = Params.create_child_work_item(attrs)

      assert %{
               title: ["can't be blank"],
               request: ["can't be blank"],
               budget_nano: ["must be greater than 0"]
             } = errors_on(changeset)
    end
  end

  describe "cancel_work_item/1" do
    test "takes an optional reason, trimmed and nil when blank" do
      assert {:ok, %{reason: nil}} = Params.cancel_work_item(%{})
      assert {:ok, %{reason: nil}} = Params.cancel_work_item(%{"reason" => "  "})

      assert {:ok, %{reason: "Not needed"}} =
               Params.cancel_work_item(%{"reason" => " Not needed "})
    end

    test "limits the length of the reason" do
      assert {:error, changeset} =
               Params.cancel_work_item(%{"reason" => String.duplicate("a", 100_001)})

      assert %{reason: ["must be at most 100000 characters"]} = errors_on(changeset)
    end
  end

  describe "ask/1" do
    test "gives every field, with wait false when not given" do
      assert {:ok, %{text: "Which door?", wait: false, regarding_id: nil}} =
               Params.ask(%{"text" => "Which door?"})

      id = Matara.Work.Ids.new_ask_id()

      assert {:ok, %{wait: true, regarding_id: ^id}} =
               Params.ask(%{
                 "text" => "Which door?",
                 "wait" => true,
                 "regarding_id" => to_string(id)
               })
    end

    test "requires text, limits it and checks wait and regarding_id" do
      assert {:error, changeset} = Params.ask(%{})
      assert %{text: ["can't be blank"]} = errors_on(changeset)

      assert {:error, changeset} =
               Params.ask(%{
                 "text" => String.duplicate("a", 20_001),
                 "wait" => "maybe",
                 "regarding_id" => Ecto.UUID.generate()
               })

      assert %{
               text: ["must be at most 20000 characters"],
               wait: ["is invalid"],
               regarding_id: ["is invalid"]
             } = errors_on(changeset)
    end
  end

  describe "answer_ask/1" do
    test "requires an answer and limits it" do
      assert {:ok, %{answer: "The back door"}} = Params.answer_ask(%{"answer" => "The back door"})
      assert {:error, changeset} = Params.answer_ask(%{"answer" => ""})
      assert %{answer: ["can't be blank"]} = errors_on(changeset)

      assert {:error, changeset} = Params.answer_ask(%{"answer" => String.duplicate("a", 20_001)})
      assert %{answer: ["must be at most 20000 characters"]} = errors_on(changeset)
    end
  end
end
