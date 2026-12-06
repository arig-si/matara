defmodule Matara.Work.WorkOrder.Params do
  @moduledoc """
  Validates and normalizes the input of each Work Order action. A function
  returns `{:ok, params}` with every field of the action, `nil` when not given,
  or `{:error, changeset}`.
  """

  import Ecto.Changeset
  import Matara.Text, only: [validate: 3, validate: 4]

  alias Matara.Input

  @submit_work_order %{
    floor_id: Ecto.UUID,
    revision_id: Ecto.UUID,
    customer_id: Ecto.UUID,
    customer_email: :string,
    due_on: :date,
    title: :string,
    request: :string,
    acceptance: :string,
    profile: :string,
    budget_nano: :integer
  }

  def submit_work_order(attrs) do
    {blank(@submit_work_order), @submit_work_order}
    |> cast(attrs, Map.keys(@submit_work_order), empty_values: [])
    |> validate_required([:floor_id, :title, :request, :budget_nano])
    |> validate(:customer_email, 160, :nonempty_string)
    |> validate(:title, 1_000, :nonempty_string)
    |> validate(:request, 100_000, :nonempty_string)
    |> validate(:acceptance, 100_000)
    |> validate(:profile, nil)
    |> validate_number(:budget_nano,
      greater_than: 0,
      less_than_or_equal_to: Input.max_bigint()
    )
    |> validate_one_customer()
    |> apply_action(:submit_work_order)
  end

  defp blank(types), do: Map.new(types, fn {field, _type} -> {field, nil} end)

  defp validate_one_customer(changeset) do
    if get_field(changeset, :customer_email) && get_field(changeset, :customer_id),
      do: add_error(changeset, :customer_email, "give either customer_email or customer_id"),
      else: changeset
  end
end
