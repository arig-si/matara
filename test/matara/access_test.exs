defmodule Matara.AccessTest do
  use Matara.DataCase, async: true

  import Matara.AcceptanceFixtures, only: [user: 1, user_token: 1, user_token: 2]

  alias Matara.Access
  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Accounts

  describe "valid_token?/1" do
    test "a token without an expiry is valid" do
      assert Access.valid_token?(%AccessToken{})
    end

    test "a token is valid until it expires" do
      now = DateTime.utc_now()

      assert Access.valid_token?(%AccessToken{expires_at: DateTime.shift(now, minute: 1)})
      refute Access.valid_token?(%AccessToken{expires_at: DateTime.shift(now, minute: -1)})
    end

    test "a revoked token is not valid, even before it expires" do
      now = DateTime.utc_now()

      refute Access.valid_token?(%AccessToken{revoked_at: now})

      refute Access.valid_token?(%AccessToken{
               revoked_at: now,
               expires_at: DateTime.shift(now, minute: 1)
             })
    end
  end

  describe "access_tokens/1 and revoked_access_tokens/1" do
    setup do
      viewer = user(:viewer)
      %{id: current} = user_token(viewer)
      %{id: revoked} = user_token(viewer, revoked_at: DateTime.utc_now())

      %{viewer: viewer, current: current, revoked: revoked}
    end

    test "Matara, Owners and admins see every token", ctx do
      %{id: other} = user_token(user(:member))

      for scope <- [Access.system_scope(), scope(:owner), scope(:admin)] do
        assert ids(Access.access_tokens(scope)) == Enum.sort([ctx.current, other])
        assert ids(Access.revoked_access_tokens(scope)) == [ctx.revoked]
      end
    end

    test "another user sees only their own tokens", ctx do
      own = Accounts.scope_for_user(ctx.viewer)
      assert ids(Access.access_tokens(own)) == [ctx.current]
      assert ids(Access.revoked_access_tokens(own)) == [ctx.revoked]

      assert ids(Access.access_tokens(scope(:member))) == []
      assert ids(Access.revoked_access_tokens(scope(:member))) == []
    end

    test "a Worker sees no tokens" do
      worker = %Scope{kind: :worker, principal: %Principal{kind: "worker", id: "wi_1"}}

      assert ids(Access.access_tokens(worker)) == []
      assert ids(Access.revoked_access_tokens(worker)) == []
    end
  end

  test "revoking a token records when, once" do
    %{id: id} = user_token(user(:viewer))
    token = Repo.get!(AccessToken, id)

    assert :ok = Access.revoke_token(token)
    assert %{revoked_at: %DateTime{} = revoked_at} = Repo.get!(AccessToken, id)

    assert {:error, :not_found} = Access.revoke_token(token)
    assert %{revoked_at: ^revoked_at} = Repo.get!(AccessToken, id)
  end

  defp scope(role), do: Accounts.scope_for_user(user(role))
  defp ids(query), do: query |> Repo.all() |> Enum.map(& &1.id) |> Enum.sort()
end
