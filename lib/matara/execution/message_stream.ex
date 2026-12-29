defmodule Matara.Execution.MessageStream do
  @moduledoc "The numbered messages between Matara and a Workbench, as the Workbench Provider protocol defines them."

  alias Matara.Access.Scope
  alias Matara.Execution.AcpLinks
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.WorkbenchProviders

  @enforce_keys [:provider_id, :workbench_id, :link, :ack_interval]
  defstruct [
    :provider_id,
    :workbench_id,
    :link,
    :ack_interval,
    :acknowledged_at,
    :ack_timer,
    acknowledged: 0,
    confirmed: 0,
    unsaved?: false
  ]

  def accept(%{link: %{received: received}}, seq) when seq <= received, do: :duplicate

  def accept(%{link: %{received: received} = link} = stream, seq) when seq == received + 1,
    do: {:ok, schedule_ack(%{stream | link: %{link | received: seq}})}

  def accept(_stream, _seq), do: :gap

  def send_messages(stream, link, lines) do
    messages = for {line, seq} <- Enum.with_index(lines, link.sent + 1), do: {seq, line}
    link = %{link | sent: link.sent + length(lines)}
    saved = AcpLinks.save(link, messages, stream.confirmed)
    Enum.each(messages, &send_message(stream, &1))
    %{stream | link: saved, confirmed: 0, unsaved?: false}
  end

  def put_link(stream, link), do: %{stream | link: link, unsaved?: true}

  def save(%{unsaved?: false} = stream), do: stream

  def save(stream) do
    saved = AcpLinks.save(stream.link, [], stream.confirmed)
    %{stream | link: saved, confirmed: 0, unsaved?: false}
  end

  def confirm(stream, last_received) do
    confirmed = max(stream.confirmed, min(last_received, stream.link.sent))
    %{stream | confirmed: confirmed, unsaved?: true}
  end

  def acknowledge(stream) do
    %{link: %{received: received}} = stream = save(%{stream | ack_timer: nil})

    if received > stream.acknowledged do
      WorkbenchProviders.send_messages_ack(
        Scope.system(),
        stream.provider_id,
        stream.workbench_id,
        received
      )

      %{stream | acknowledged: received, acknowledged_at: now_ms()}
    else
      stream
    end
  end

  def resend(stream, last_received) do
    RetransmissionBuffer.confirm(stream.workbench_id, last_received)

    stream.workbench_id
    |> RetransmissionBuffer.list(last_received)
    |> Enum.each(&send_message(stream, &1))

    %{stream | confirmed: 0, acknowledged: 0, ack_timer: nil}
  end

  def reset(stream, link) do
    saved = AcpLinks.reset(stream.workbench_id, %{link | sent: 0, received: 0})
    %{stream | link: saved, confirmed: 0, unsaved?: false, acknowledged: 0, ack_timer: nil}
  end

  defp send_message(stream, {seq, line}) do
    WorkbenchProviders.send_agent_message(
      Scope.system(),
      stream.provider_id,
      stream.workbench_id,
      seq,
      line
    )
  end

  defp schedule_ack(%{ack_timer: nil} = stream),
    do: %{stream | ack_timer: Process.send_after(self(), :ack_due, ack_delay(stream))}

  defp schedule_ack(stream), do: stream

  defp ack_delay(%{acknowledged_at: nil}), do: 0

  defp ack_delay(stream), do: max(stream.ack_interval - (now_ms() - stream.acknowledged_at), 0)

  defp now_ms, do: System.monotonic_time(:millisecond)
end
