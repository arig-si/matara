defmodule Matara.Work.WorkItemAllocation do
  @moduledoc false
  use Matara.OpenApi

  @primary_key false
  embedded_schema do
    field :budget_nano, :integer
    field :spent_nano, :integer
    field :held_nano, :integer
    field :unallocated_nano, :integer
    field :children, {:array, :map}
  end

  open_api_property(key: :budget_nano, schema: integer(1))
  open_api_property(key: :spent_nano, schema: integer(0))

  open_api_property(
    key: :held_nano,
    schema: %{
      integer(0)
      | description: "What the open children may still spend: their budgets less their spend."
    }
  )

  open_api_property(
    key: :unallocated_nano,
    schema: %{
      integer(0)
      | minimum: nil,
        description: "The budget less the spend and what the open children hold."
    }
  )

  open_api_property(
    key: :children,
    schema: %{
      array(Matara.OpenApiSchema.ChildWorkItemResponse)
      | description: "The Work Items the item created."
    }
  )

  @fields ~w(budget_nano spent_nano held_nano unallocated_nano children)a

  open_api_schema(
    title: "WorkItemAllocation",
    description: "How a Work Item's budget is spent and held by the Work Items it created.",
    properties: @fields,
    required: @fields
  )
end
