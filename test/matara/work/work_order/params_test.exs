defmodule Matara.Work.WorkOrder.ParamsTest do
  use ExUnit.Case, async: true

  import Matara.DataCase, only: [errors_on: 1]

  alias Matara.Ids
  alias Matara.Work.WorkOrder.Params

  @floor_id to_string(Ids.new_floor_id())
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
                floor_id: floor_id,
                revision_id: nil,
                customer_id: nil,
                customer_email: nil,
                due_on: ~D[2026-12-31],
                title: "Delivery",
                request: "Prepare the delivery",
                acceptance: nil,
                budget_nano: 100
              }} = Params.submit_work_order(attrs)

      assert to_string(floor_id) == @floor_id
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

      id = Ids.new_ask_id()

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

  describe "report_spend/1" do
    test "takes the amount and the details of the spend" do
      attrs = %{
        "amount_nano" => 25,
        "input_tokens" => 10,
        "output_tokens" => 20,
        "cache_read_tokens" => 30,
        "cache_write_tokens" => 40,
        "model" => "claude",
        "estimate" => true
      }

      assert {:ok,
              %{
                amount_nano: 25,
                input_tokens: 10,
                output_tokens: 20,
                cache_read_tokens: 30,
                cache_write_tokens: 40,
                model: "claude",
                estimate: true
              }} == Params.report_spend(attrs)
    end

    test "drops details it cannot use, as before" do
      attrs = %{
        "amount_nano" => 0,
        "input_tokens" => -1,
        "output_tokens" => "20",
        "cache_read_tokens" => Matara.Input.max_bigint() + 1,
        "model" => "",
        "estimate" => "yes"
      }

      assert {:ok,
              %{
                amount_nano: 0,
                input_tokens: nil,
                output_tokens: nil,
                cache_read_tokens: Matara.Input.max_bigint(),
                cache_write_tokens: nil,
                model: nil,
                estimate: nil
              }} == Params.report_spend(attrs)

      assert {:ok, %{model: model}} =
               Params.report_spend(%{"amount_nano" => 1, "model" => String.duplicate("m", 300)})

      assert String.length(model) == 200
    end

    test "requires an amount from zero to 64 bits" do
      assert {:error, changeset} = Params.report_spend(%{})
      assert %{amount_nano: ["can't be blank"]} = errors_on(changeset)

      for amount <- [-1, Matara.Input.max_bigint() + 1, "many"] do
        assert {:error, changeset} = Params.report_spend(%{"amount_nano" => amount})
        assert %{amount_nano: [_]} = errors_on(changeset)
      end
    end
  end

  describe "change_budget/1" do
    test "takes a change up or down" do
      assert {:ok, %{delta_nano: 5}} == Params.change_budget(%{"delta_nano" => 5})
      assert {:ok, %{delta_nano: -5}} == Params.change_budget(%{"delta_nano" => -5})
    end

    test "requires a change that is not zero and fits 64 bits" do
      assert {:error, changeset} = Params.change_budget(%{})
      assert %{delta_nano: ["can't be blank"]} = errors_on(changeset)

      assert {:error, changeset} = Params.change_budget(%{"delta_nano" => 0})

      assert %{delta_nano: ["must change the budget to a positive 64-bit value"]} =
               errors_on(changeset)

      max = Matara.Input.max_bigint()

      for delta <- [max + 1, -max - 2] do
        assert {:error, changeset} = Params.change_budget(%{"delta_nano" => delta})
        assert %{delta_nano: [_]} = errors_on(changeset)
      end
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

  describe "upsert_work_parts/1" do
    test "keeps only the fields each part gives" do
      parts = [
        %{"key" => "core", "title" => "Prove the core idea", "depends_on" => []},
        %{"key" => "build", "title" => nil, "state" => "done"}
      ]

      assert Params.upsert_work_parts(%{"parts" => parts}) ==
               {:ok,
                [
                  %{key: "core", title: "Prove the core idea", depends_on: []},
                  %{key: "build", state: :done}
                ]}
    end

    test "names the part and the field it refuses" do
      parts = [
        %{"key" => "core", "title" => "Core"},
        %{"title" => String.duplicate("a", 1_001), "state" => "finished", "depends_on" => "core"},
        %{"key" => String.duplicate("a", 65), "title" => ""},
        nil
      ]

      assert {:error, %{errors: errors}} = Params.upsert_work_parts(%{"parts" => parts})

      assert errors |> Enum.map(fn {:parts, {_message, opts}} -> opts[:path] end) |> Enum.sort() ==
               [
                 "parts[1].depends_on",
                 "parts[1].key",
                 "parts[1].state",
                 "parts[1].title",
                 "parts[2].key",
                 "parts[2].title",
                 "parts[3].key"
               ]
    end

    test "takes at most 100 parts" do
      parts = for n <- 1..101, do: %{"key" => "part-#{n}", "title" => "Part #{n}"}

      assert {:ok, [_ | _]} = Params.upsert_work_parts(%{"parts" => tl(parts)})
      assert {:error, %{errors: [parts: _]}} = Params.upsert_work_parts(%{"parts" => parts})
      assert {:error, %{errors: [parts: _]}} = Params.upsert_work_parts(%{})
    end
  end
end
