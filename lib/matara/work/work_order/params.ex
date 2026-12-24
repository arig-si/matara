defmodule Matara.Work.WorkOrder.Params do
  @moduledoc false

  import Ecto.Changeset
  import Matara.Text, only: [validate: 3, validate: 4]

  alias Matara.Ids
  alias Matara.Input
  alias Matara.Work.WorkPartState

  @submit_work_order %{
    floor_id: :any,
    revision_id: :any,
    customer_id: Ecto.UUID,
    customer_email: :string,
    due_on: :date,
    title: :string,
    request: :string,
    acceptance: :string,
    budget_nano: :integer
  }

  def submit_work_order(attrs) do
    {blank(@submit_work_order), @submit_work_order}
    |> cast(attrs, Map.keys(@submit_work_order), empty_values: [])
    |> validate_required([:floor_id, :title, :request, :budget_nano])
    |> update_change(:floor_id, &parse_floor_id/1)
    |> validate_change(:floor_id, fn _, id ->
      if id == :error, do: [floor_id: "is invalid"], else: []
    end)
    |> update_change(:revision_id, &parse_revision_id/1)
    |> validate_change(:revision_id, fn _, id ->
      if id == :error, do: [revision_id: "is invalid"], else: []
    end)
    |> validate(:customer_email, 160, :nonempty_string)
    |> validate(:title, 1_000, :nonempty_string)
    |> validate(:request, 100_000, :nonempty_string)
    |> validate(:acceptance, 100_000)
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
    id: :string,
    title: :string,
    request: :string,
    acceptance: :string,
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
    |> validate_number(:budget_nano,
      greater_than: 0,
      less_than_or_equal_to: Input.max_bigint()
    )
    |> validate(:supplier, 64, :nonempty_string)
    |> update_change(:id, &parse_work_item_id/1)
    |> validate_change(:id, fn _, id ->
      if id == :error, do: [id: "must be a Work Item id"], else: []
    end)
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

  def clear_blocker(attrs) do
    types = %{reason: :string}

    {blank(types), types}
    |> cast(attrs, Map.keys(types), empty_values: [])
    |> validate(:reason, 100_000)
    |> update_change(:reason, &blank_to_nil/1)
    |> apply_action(:clear_blocker)
  end

  def raise_blocker(attrs) do
    types = %{id: :string, reason: :string, detail: :string}

    {blank(types), types}
    |> cast(attrs, Map.keys(types), empty_values: [])
    |> validate_required([:reason])
    |> validate(:reason, 100, :nonempty_string)
    |> validate(:detail, 20_000)
    |> update_change(:id, &parse_blocker_id/1)
    |> validate_change(:id, fn _, id ->
      if id == :error, do: [id: "must be a Blocker id"], else: []
    end)
    |> apply_action(:raise_blocker)
  end

  @work_part %{
    key: :string,
    title: :string,
    state: Ecto.ParameterizedType.init(Ecto.Enum, values: WorkPartState.values()),
    depends_on: {:array, :string}
  }
  @work_parts_limit 100

  def upsert_work_parts(%{"parts" => parts})
      when is_list(parts) and length(parts) <= @work_parts_limit do
    changesets = Enum.map(parts, &work_part/1)

    errors =
      for {changeset, index} <- Enum.with_index(changesets),
          {field, {message, opts}} <- changeset.errors,
          do: {:parts, {message, Keyword.put(opts, :path, "parts[#{index}].#{field}")}}

    if errors == [],
      do: {:ok, Enum.map(changesets, &apply_changes/1)},
      else: {:error, %{change({%{}, %{}}) | errors: errors, valid?: false}}
  end

  def upsert_work_parts(_attrs),
    do: Input.invalid_input(:parts, "must be an array of at most #{@work_parts_limit} parts")

  defp work_part(attrs) when not is_map(attrs), do: work_part(%{})

  defp work_part(attrs) do
    {%{}, @work_part}
    |> cast(attrs, Map.keys(@work_part), empty_values: [])
    |> validate_required([:key])
    |> validate(:key, 64, :nonempty_string)
    |> validate(:title, 1_000, :nonempty_string)
  end

  @ask %{id: :string, text: :string, wait: :boolean, regarding_id: :string}

  def ask(attrs) do
    {blank(@ask), @ask}
    |> cast(attrs, Map.keys(@ask), empty_values: [])
    |> validate_required([:text])
    |> validate(:text, 20_000, :nonempty_string)
    |> update_change(:id, &parse_ask_id/1)
    |> validate_change(:id, fn _, id ->
      if id == :error, do: [id: "must be an Ask id"], else: []
    end)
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

  @spend_details [:input_tokens, :output_tokens, :cache_read_tokens, :cache_write_tokens]

  def report_spend(attrs) do
    types = %{amount_nano: :integer}

    {blank(types), types}
    |> cast(attrs, Map.keys(types), empty_values: [])
    |> validate_required([:amount_nano])
    |> validate_number(:amount_nano,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: Input.max_bigint()
    )
    |> apply_action(:report_spend)
    |> case do
      {:ok, params} -> {:ok, Map.merge(params, spend_details(attrs))}
      error -> error
    end
  end

  def change_budget(attrs) do
    types = %{delta_nano: :integer}
    max = Input.max_bigint()

    {blank(types), types}
    |> cast(attrs, Map.keys(types), empty_values: [])
    |> validate_required([:delta_nano])
    |> validate_number(:delta_nano,
      greater_than_or_equal_to: -max - 1,
      less_than_or_equal_to: max
    )
    |> validate_change(:delta_nano, fn _, delta ->
      if delta == 0,
        do: [delta_nano: "must change the budget to a positive 64-bit value"],
        else: []
    end)
    |> apply_action(:change_budget)
  end

  defp spend_details(attrs) do
    counts = Map.new(@spend_details, &{&1, token_count(given(attrs, &1))})

    Map.merge(counts, %{
      model: model(given(attrs, :model)),
      estimate: estimate(given(attrs, :estimate))
    })
  end

  defp given(attrs, field), do: Map.get(attrs, Atom.to_string(field), Map.get(attrs, field))

  defp token_count(count) when is_integer(count) and count >= 0,
    do: min(count, Input.max_bigint())

  defp token_count(_count), do: nil

  defp model(value) when is_binary(value) and byte_size(value) > 0 do
    if String.valid?(value) and not String.contains?(value, <<0>>) do
      String.slice(value, 0, 200)
    end
  end

  defp model(_value), do: nil

  defp estimate(value) when is_boolean(value), do: value
  defp estimate(_value), do: nil

  defp parse_blocker_id(value) do
    case Ids.parse_blocker_id(value) do
      {:ok, id} -> id
      :error -> :error
    end
  end

  defp parse_floor_id(value), do: parsed(Ids.parse_floor_id(value))
  defp parse_revision_id(nil), do: nil
  defp parse_revision_id(value), do: parsed(Ids.parse_revision_id(value))
  defp parse_ask_id(value), do: parsed(Ids.parse_ask_id(value))
  defp parse_work_item_id(value), do: parsed(Ids.parse_work_item_id(value))

  defp parsed({:ok, id}), do: id
  defp parsed(:error), do: :error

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
