defmodule Matara.ExtensionsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Extension

  @identifier "com.example.tickets"
  @url "wss://tickets.example:4000/matara"

  setup do
    %{owner: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))}
  end

  describe "register/3" do
    test "with an invalid identifier returns an error", %{owner: owner} do
      for identifier <- [
            "single",
            "Example.test",
            "foo.-bar",
            "foo.bar-",
            "foo..bar",
            String.duplicate("a", 64) <> ".test",
            Enum.join(List.duplicate(String.duplicate("a", 63), 4), ".")
          ] do
        assert {:error, changeset} =
                 Extensions.register(owner, identifier, %{"websocket_url" => @url})

        assert %{identifier: [_]} = errors_on(changeset)
      end
    end

    test "with an invalid websocket_url returns an error", %{owner: owner} do
      for url <- [
            nil,
            "",
            "wss://",
            "ws:///matara",
            "https://tickets.example",
            "tickets.example",
            "ws://tickets.example:0",
            "ws://tickets.example:65536",
            "ws://tickets.example/a b"
          ] do
        assert {:error, changeset} =
                 Extensions.register(owner, @identifier, %{"websocket_url" => url})

        assert %{websocket_url: ["must be a ws:// or wss:// URL with a host"]} =
                 errors_on(changeset)
      end
    end

    test "without a websocket_url returns an error", %{owner: owner} do
      assert {:error, changeset} = Extensions.register(owner, @identifier, %{})

      assert %{websocket_url: ["must be a ws:// or wss:// URL with a host"]} =
               errors_on(changeset)
    end

    test "replaces the key on each registration", %{owner: owner} do
      assert {:ok, %{key: first}} =
               Extensions.register(owner, @identifier, %{"websocket_url" => @url})

      assert {:ok, %{key: second}} =
               Extensions.register(owner, @identifier, %{"websocket_url" => @url})

      assert first != second
      assert {:ok, <<_::256>>} = Base.url_decode64(second, padding: false)
    end

    test "stores the key encrypted and keeps the ciphertext out of inspect", %{owner: owner} do
      {:ok, %{key: key}} = Extensions.register(owner, @identifier, %{"websocket_url" => @url})

      stored = Repo.get!(Extension, @identifier)
      refute stored.ciphertext =~ key
      refute inspect(stored) =~ stored.ciphertext
    end
  end

  describe "set_enabled/3" do
    setup %{owner: owner} do
      {:ok, response} = Extensions.register(owner, @identifier, %{"websocket_url" => @url})
      %{extension: Extensions.get_extension!(owner, @identifier), response: response}
    end

    test "turns the Extension off and on and keeps the rest", ctx do
      assert ctx.response.enabled

      assert {:ok, %{enabled: false}} =
               Extensions.set_enabled(ctx.owner, ctx.extension, %{"enabled" => false})

      disabled = Extensions.get_extension!(ctx.owner, @identifier)
      refute disabled.enabled

      assert {:ok, _enabled} =
               Extensions.set_enabled(ctx.owner, disabled, %{
                 "enabled" => true,
                 "websocket_url" => "ws://elsewhere.example"
               })

      enabled = Extensions.get_extension!(ctx.owner, @identifier)

      assert Map.take(enabled, [:enabled, :websocket_url, :ciphertext, :registered_at]) ==
               Map.take(ctx.extension, [:enabled, :websocket_url, :ciphertext, :registered_at])
    end

    test "without a boolean returns an error", ctx do
      for attrs <- [%{}, %{"enabled" => nil}, %{"enabled" => "off"}] do
        assert {:error, changeset} = Extensions.set_enabled(ctx.owner, ctx.extension, attrs)
        assert %{enabled: ["must be true or false"]} = errors_on(changeset)
      end
    end

    test "refuses to enable an Extension without a websocket_url", ctx do
      extension =
        ctx.extension
        |> Ecto.Changeset.change(enabled: false, websocket_url: "")
        |> Repo.update!()

      assert {:error, changeset} =
               Extensions.set_enabled(ctx.owner, extension, %{"enabled" => true})

      assert %{enabled: [_]} = errors_on(changeset)

      assert {:ok, %{enabled: true}} =
               Extensions.register(ctx.owner, @identifier, %{"websocket_url" => @url})
    end

    test "registers a disabled Extension when asked to", %{owner: owner} do
      assert {:ok, %{enabled: false}} =
               Extensions.register(owner, @identifier, %{
                 "websocket_url" => @url,
                 "enabled" => false
               })
    end
  end

  describe "list/2" do
    test "with an invalid cursor and limit returns an error", %{owner: owner} do
      assert {:error, changeset} =
               Extensions.list(owner, %{"after" => "invalid", "limit" => "101"})

      assert %{after: _, limit: _} = errors_on(changeset)
    end
  end
end
