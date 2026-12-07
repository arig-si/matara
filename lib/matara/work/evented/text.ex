defmodule Matara.Work.Evented.Text do
  @moduledoc """
  A large text of a Work Order, such as a Work Item's request or an Ask's
  answer, kept out of the events that refer to it. A text is never changed:
  its id is derived from its Work Order and its body, so the same body in the
  same Work Order is stored once, and a different body is a different text.

  An event refers to a text by a field that ends in `_text_id`, or by
  `text_id`. `refer/3` turns the texts of a command's params into such ids and
  returns the bodies to write; `insert/3` writes, in the event's transaction,
  the texts an event refers to.
  """

  use Ecto.Schema

  alias Ecto.Multi
  alias Matara.Work.Ids

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  schema "work_texts" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :body, :string
  end

  def id(work_order_id, body) do
    <<id::binary-size(16), _rest::binary>> =
      :crypto.hash(:sha256, [TypeID.uuid_bytes(work_order_id), body])

    Ecto.UUID.cast!(id)
  end

  def refer(params, work_order_id, fields) do
    Enum.reduce(fields, {params, %{}}, fn field, {params, texts} ->
      {body, params} = Map.pop(params, field)
      key = if field == :text, do: :text_id, else: :"#{field}_text_id"

      case body do
        nil ->
          {Map.put(params, key, nil), texts}

        body ->
          id = id(work_order_id, body)
          {Map.put(params, key, id), Map.put(texts, id, body)}
      end
    end)
  end

  def ids(%module{} = event) do
    for field <- module.__schema__(:fields),
        text_field?(field),
        id = Map.fetch!(event, field),
        not is_nil(id),
        uniq: true,
        do: id
  end

  def insert(multi, event, texts) do
    case ids(event) do
      [] ->
        multi

      ids ->
        rows =
          for id <- ids,
              do: %{id: id, work_order_id: event.work_order_id, body: Map.fetch!(texts, id)}

        Multi.insert_all(multi, {__MODULE__, make_ref()}, __MODULE__, rows,
          on_conflict: :nothing,
          conflict_target: :id
        )
    end
  end

  defp text_field?(field),
    do: field == :text_id or String.ends_with?(Atom.to_string(field), "_text_id")
end
