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

  describe "list/2" do
    test "with an invalid cursor and limit returns an error", %{owner: owner} do
      assert {:error, changeset} =
               Extensions.list(owner, %{"after" => "invalid", "limit" => "101"})

      assert %{after: _, limit: _} = errors_on(changeset)
    end
  end
end
