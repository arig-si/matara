defmodule Matara.Work.Evented.RunnerReport do
  @moduledoc """
  Reads what a runner, or the runtime that runs it, reports about a Work Item:
  a heartbeat, its actual state and its session status. It holds the same
  rules as `Matara.Work.UseCases.Heartbeats` and `Matara.Work.UseCases.Runs`.
  """

  import Matara.Input, only: [parse_input: 2, parse_input: 3, invalid_input: 2]

  alias Matara.Work.Ids

  @max_runners 10_000
  @max_reported_run 2_147_483_647
  @actual_values ~w(running waiting suspended stopped crashed image_incompatible)
  @report_rules [
    waiting_for: {:nonempty_string, 200},
    until: :string,
    reason: {:string, 2_000},
    retry: {:at_least, 1},
    retries: {:at_least, 1},
    turn: {:at_least, 1},
    crashes: {:at_least, 0},
    run: {:at_least, 0}
  ]
  @actual_rules Keyword.take(@report_rules, [:waiting_for, :reason, :crashes, :run])
  @session_rules Keyword.delete(@report_rules, :crashes)
  @session_fields Keyword.keys(@session_rules)
  @session_statuses %{
    "working" => {[], [:turn, :run]},
    "idle" => {[], [:reason, :run]},
    "waiting" => {[:waiting_for], [:until, :reason, :turn, :run]},
    "retrying" => {[:until, :retry, :retries], [:reason, :turn, :run]},
    "gave_up" => {[:reason], [:turn, :run]}
  }

  def heartbeat(attrs) do
    with {:ok, %{run: run}} <- parse_input(attrs, run: {:at_least, 0}), do: {:ok, run}
  end

  def heartbeats(%{"runners" => runners})
      when is_list(runners) and length(runners) <= @max_runners do
    beats =
      for %{"work_item_id" => id} = line <- runners,
          {:ok, id} <- [Ids.parse_work_item_id(id)],
          run = Map.get(line, "run", :unknown),
          run == :unknown or (is_integer(run) and run in 0..@max_reported_run),
          reduce: %{} do
        beats -> Map.update(beats, TypeID.uuid(id), [run], &[run | &1])
      end

    {:ok, beats}
  end

  def heartbeats(_attrs),
    do: invalid_input(:runners, "must be a list of at most #{@max_runners} entries")

  def actual(attrs) do
    with {:ok, %{value: value}} <- parse_input(attrs, value: @actual_values),
         {:ok, values} <- actual_fields(value, attrs) do
      facts =
        values
        |> Map.take([:crashes, :run])
        |> Map.merge(%{waiting_for: values[:waiting_for], reason: values[:reason], value: value})

      {:ok, stringify(facts)}
    end
  end

  def session(attrs) do
    with {:ok, %{status: status}} <- parse_input(attrs, status: Map.keys(@session_statuses)),
         {:ok, output} <- setup_output(status, attrs),
         {:ok, values} <- session_fields(status, attrs) do
      facts =
        @session_fields
        |> Map.new(&{&1, values[&1]})
        |> Map.put(:status, status)

      {:ok, stringify(facts), output}
    end
  end

  defp stringify(facts), do: Map.new(facts, fn {key, value} -> {Atom.to_string(key), value} end)

  defp actual_fields("image_incompatible", attrs) do
    rules = [run: {:at_least, 1}, reason: {:nonblank_string, 2_000}]

    with {:ok, values} <- parse_fields(attrs, rules, [:run, :reason], [:waiting_for, :crashes]) do
      {:ok, Map.update!(values, :reason, &String.trim/1)}
    end
  end

  defp actual_fields("waiting", attrs),
    do: parse_fields(attrs, @actual_rules, [:waiting_for], [])

  defp actual_fields(_value, attrs),
    do: parse_fields(attrs, @actual_rules, [], [:waiting_for])

  defp session_fields("waiting", %{"waiting_for" => "approval"} = attrs) do
    rules = [
      waiting_for: ["approval"],
      run: :integer,
      turn: {:at_least, 1},
      runner_session_id: :id
    ]

    parse_fields(attrs, rules, Keyword.keys(rules), [:until, :reason, :retry, :retries])
  end

  defp session_fields(status, attrs) do
    {required, optional} = Map.fetch!(@session_statuses, status)
    refused = @session_fields -- (required ++ optional)

    rules =
      if status == "gave_up",
        do: Keyword.put(@session_rules, :reason, {:nonempty_string, 2_000}),
        else: @session_rules

    with {:ok, values} <- parse_fields(attrs, rules, [:run | required], refused),
         :ok <- check_until(values),
         :ok <- check_retries(values) do
      {:ok, values}
    end
  end

  defp setup_output(_status, attrs) when not is_map_key(attrs, "setup_output"), do: {:ok, nil}

  defp setup_output("gave_up", %{"setup_output" => output}) when is_binary(output) do
    if Regex.match?(~r/\A.{0,2000}\z/su, output),
      do: {:ok, output},
      else: invalid_input(:setup_output, "must contain at most 2000 Unicode characters")
  end

  defp setup_output("gave_up", _attrs), do: invalid_input(:setup_output, "must be a string")

  defp setup_output(_status, _attrs),
    do: invalid_input(:setup_output, "is not allowed for this report")

  defp parse_fields(attrs, rules, required, refused) do
    case Enum.find(refused, &Map.has_key?(attrs, Atom.to_string(&1))) do
      nil ->
        rules = Keyword.drop(rules, refused)

        optional =
          for {field, _rule} <- rules,
              field not in required,
              field == :reason or not Map.has_key?(attrs, Atom.to_string(field)),
              do: field

        parse_input(attrs, rules, optional)

      field ->
        invalid_input(field, "is not allowed for this report")
    end
  end

  defp check_until(%{until: until}) do
    rfc3339 =
      ~r/\A[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt][0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?([Zz]|[+-][0-9]{2}:[0-9]{2})\z/

    with true <- Regex.match?(rfc3339, until),
         {:ok, _timestamp, _offset} <- DateTime.from_iso8601(String.upcase(until)) do
      :ok
    else
      _ -> invalid_input(:until, "must be an RFC 3339 time")
    end
  end

  defp check_until(_values), do: :ok

  defp check_retries(%{retry: retry, retries: retries}) when retries < retry,
    do: invalid_input(:retries, "must be at least retry")

  defp check_retries(_values), do: :ok
end
