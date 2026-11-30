defmodule Matara.Work.SpendReport do
  @moduledoc false
  use Matara.Schema

  alias Matara.Work.Item

  @max_token_count Matara.Work.Input.max_bigint()
  @token_fields [:input_tokens, :output_tokens, :cache_read_tokens, :cache_write_tokens]

  schema "work_spend_reports" do
    field :item_id, :binary_id
    field :station_id, :binary_id
    field :amount_nano, :integer
    field :input_tokens, :integer
    field :output_tokens, :integer
    field :cache_read_tokens, :integer
    field :cache_write_tokens, :integer
    field :model, :string
    field :estimate, :boolean
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def new(item, amount, attrs) do
    counts =
      Map.new(@token_fields, fn field ->
        {field, token_count(attrs[Atom.to_string(field)])}
      end)

    struct!(
      %__MODULE__{
        item_id: item.id,
        station_id: item.station_id,
        amount_nano: amount,
        model: model(attrs["model"]),
        estimate: estimate(attrs["estimate"])
      },
      counts
    )
  end

  def receipt(item, nil) do
    Map.merge(Item.project(item), %{filed: false, amount_nano: 0, spend_report_id: nil})
  end

  def receipt(item, report) do
    Map.merge(item, %{filed: true, amount_nano: report.amount_nano, spend_report_id: report.id})
  end

  defp estimate(value) when is_boolean(value), do: value
  defp estimate(_value), do: nil

  defp token_count(count) when is_integer(count) and count >= 0, do: min(count, @max_token_count)
  defp token_count(_count), do: nil

  defp model(value) when is_binary(value) and byte_size(value) > 0 do
    if String.valid?(value) and not String.contains?(value, <<0>>) do
      String.slice(value, 0, 200)
    end
  end

  defp model(_value), do: nil
end
