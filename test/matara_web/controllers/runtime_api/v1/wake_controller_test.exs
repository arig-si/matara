defmodule MataraWeb.RuntimeApi.V1.WakeControllerTest do
  use MataraWeb.ConnCase, async: false

  import Ecto.Query
  import MataraWeb.RuntimeApi.WakeStream

  alias Matara.Access.AccessToken
  alias Matara.CrossContext
  alias Matara.Repo
  alias Matara.Work
  alias Matara.WorkSubscribers

  setup [:register_and_authorize_runtime, :authorize_runner]

  setup %{runner: runner} do
    WorkSubscribers.run(WorkSubscribers.all())
    {url, headers} = wake_url(runner)
    {:ok, scope} = CrossContext.authenticate_token(runner)
    %{subscribers: WorkSubscribers.all(), url: url, headers: headers, runner_scope: scope}
  end

  describe "show" do
    test "streams state, a repeated positive count after zero, and cancellation", ctx do
      %{scope: customer, runner_scope: runner, item: id, url: url, headers: headers} = ctx

      stream = Req.get!(url, headers: headers, into: :self)
      assert stream.status == 200
      assert ["text/event-stream" <> _] = Req.Response.get_header(stream, "content-type")
      baseline = frame("approval_changed", %{revision: 0})
      await_frames(stream, frame("state", %{state: "in_handoff"}) <> baseline)

      act_and_settle(ctx, customer, "change_budget", %{"delta_nano" => 1})
      await_frames(stream, frame("inbox", %{pending: 1}))
      assert {:ok, %{pending: 0}} = Work.read_inbox(runner, id)

      for _ <- 1..2 do
        act_and_settle(ctx, runner, "commit", %{"understanding" => "Ready"})
        await_frames(stream, frame("state", %{state: "in_work"}))
        act_and_settle(ctx, customer, "amend", %{"reply" => "Clarified"})

        await_frames(
          stream,
          frame("state", %{state: "in_handoff"}) <> frame("inbox", %{pending: 1})
        )

        assert {:ok, %{pending: 0}} = Work.read_inbox(runner, id)
      end

      act_and_settle(ctx, customer, "cancel", %{})

      cancelled = frame("cancelled", %{state: "cancelled"})
      await_frames(stream, frame("state", %{state: "cancelled"}) <> cancelled)
      assert next_chunk(stream) == [:done]

      assert Req.get!(url, headers: headers).body ==
               frame("state", %{state: "cancelled"}) <> baseline <> cancelled
    end

    test "ends the stream when its runner token is gone without a revocation notice", ctx do
      stream = Req.get!(ctx.url, headers: ctx.headers, into: :self)
      assert stream.status == 200

      await_frames(
        stream,
        frame("state", %{state: "in_handoff"}) <> frame("approval_changed", %{revision: 0})
      )

      Repo.delete_all(from token in AccessToken, where: token.id == ^ctx.runner_scope.token_id)

      assert next_chunk(stream) == [:done]
    end
  end

  defp act_and_settle(ctx, scope, action, attrs) do
    assert {:ok, _} = act(scope, ctx.item, action, attrs)
    WorkSubscribers.run(ctx.subscribers)
  end
end
