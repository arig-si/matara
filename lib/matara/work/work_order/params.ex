defmodule Matara.Work.WorkOrder.Params do
  @moduledoc """
  Validates and normalizes the input of each Work Order action. A function
  returns `{:ok, params}` with every field of the action, `nil` when not given,
  or `{:error, changeset}`.
  """

  import Ecto.Changeset
  import Matara.Text, only: [validate: 3, validate: 4]

  alias Matara.Input
  alias Matara.Work.Ids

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

  def commit_work_item(attrs) do
    %{understanding: :string}
    |> required_text(attrs, :understanding, "must not be empty")
    |> apply_action(:commit_work_item)
  end

  def push_back_work_item(attrs) do
    %{reasons: :string}
    |> required_text(attrs, :reasons, "must not be empty")
    |> apply_action(:push_back_work_item)
  end

  @amend_work_item %{reply: :string, title: :string, request: :string, acceptance: :string}

  def amend_work_item(attrs) do
    @amend_work_item
    |> required_text(attrs, :reply, "must not be empty")
    |> validate(:title, 1_000, :nonempty_string)
    |> validate(:request, 100_000, :nonempty_string)
    |> validate(:acceptance, 100_000)
    |> apply_action(:amend_work_item)
  end

  def return_work_item(attrs) do
    types = %{result: :string}

    {blank(types), types}
    |> cast(attrs, Map.keys(types), empty_values: [])
    |> validate_required([:result])
    |> validate(:result, 100_000, :nonempty_string)
    |> apply_action(:return_work_item)
  end

  def accept_work_item(attrs) do
    {%{}, %{}}
    |> cast(attrs, [])
    |> apply_action(:accept_work_item)
  end

  def reject_work_item(attrs) do
    %{reason: :string}
    |> required_text(attrs, :reason, "must say what the supplier should change")
    |> apply_action(:reject_work_item)
  end

  @create_child_work_item %{
    title: :string,
    request: :string,
    acceptance: :string,
    profile: :string,
    budget_nano: :integer,
    supplier: :string,
    supplying_station_id: Ecto.UUID
  }

  def create_child_work_item(attrs) do
    {blank(@create_child_work_item), @create_child_work_item}
    |> cast(attrs, Map.keys(@create_child_work_item), empty_values: [])
    |> validate_required([:title, :request, :budget_nano])
    |> validate(:title, 1_000, :nonempty_string)
    |> validate(:request, 100_000, :nonempty_string)
    |> validate(:acceptance, 100_000)
    |> validate(:profile, nil)
    |> validate_number(:budget_nano,
      greater_than: 0,
      less_than_or_equal_to: Input.max_bigint()
    )
    |> validate(:supplier, 64, :nonempty_string)
    |> validate_one_target()
    |> apply_action(:create_child_work_item)
  end

  def cancel_work_item(attrs) do
    types = %{reason: :string}

    {blank(types), types}
    |> cast(attrs, Map.keys(types), empty_values: [])
    |> validate(:reason, 100_000)
    |> update_change(:reason, &blank_to_nil/1)
    |> apply_action(:cancel_work_item)
  end

  @ask %{text: :string, wait: :boolean, regarding_id: :string}

  def ask(attrs) do
    {blank(@ask), @ask}
    |> cast(attrs, Map.keys(@ask), empty_values: [])
    |> validate_required([:text])
    |> validate(:text, 20_000, :nonempty_string)
    |> update_change(:regarding_id, &parse_ask_id/1)
    |> validate_change(:regarding_id, fn _, id ->
      if id == :error, do: [regarding_id: "is invalid"], else: []
    end)
    |> then(&put_change(&1, :wait, get_field(&1, :wait) || false))
    |> apply_action(:ask)
  end

  def answer_ask(attrs) do
    types = %{answer: :string}

    {blank(types), types}
    |> cast(attrs, Map.keys(types), empty_values: [])
    |> validate_required([:answer])
    |> validate(:answer, 20_000, :nonempty_string)
    |> apply_action(:answer_ask)
  end

  defp parse_ask_id(value) do
    case Ids.parse_ask_id(value) do
      {:ok, id} -> id
      :error -> :error
    end
  end

  defp blank_to_nil(text) do
    case String.trim(text) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp validate_one_target(changeset) do
    case {get_field(changeset, :supplier), get_field(changeset, :supplying_station_id)} do
      {nil, nil} -> validate_required(changeset, [:supplying_station_id])
      {supplier, id} when is_nil(supplier) or is_nil(id) -> changeset
      _both -> add_error(changeset, :supplier, "give either supplier or supplying_station_id")
    end
  end

  defp required_text(types, attrs, field, message) do
    {blank(types), types}
    |> cast(attrs, Map.keys(types), empty_values: [])
    |> validate_required([field], message: message)
    |> validate_change(field, fn _, text ->
      if String.trim(text) == "", do: [{field, message}], else: []
    end)
    |> validate(field, 100_000)
  end

  defp blank(types), do: Map.new(types, fn {field, _type} -> {field, nil} end)

  defp validate_one_customer(changeset) do
    if get_field(changeset, :customer_email) && get_field(changeset, :customer_id),
      do: add_error(changeset, :customer_email, "give either customer_email or customer_id"),
      else: changeset
  end
end
