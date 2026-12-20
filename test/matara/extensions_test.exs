defmodule Matara.ExtensionsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Extension

  @identifier "com.example.tickets"
  @address "https://tickets.example/api%2Fv1/"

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
                 Extensions.register(owner, identifier, %{"address" => @address})

        assert %{identifier: [_]} = errors_on(changeset)
      end
    end

    test "with an invalid address returns an error", %{owner: owner} do
      for address <- [
            nil,
            "https:///api",
            "ftp://tickets.example",
            "http://user@tickets.example",
            "http://tickets.example:",
            "http://tickets.example:0",
            "http://tickets.example:65536",
            "http://tickets.example/a b",
            "http://tickets.example/a%2",
            "http://tickets.example/\n",
            "http://tickets.example/?",
            "http://tickets.example/#"
          ] do
        assert {:error, changeset} =
                 Extensions.register(owner, @identifier, %{"address" => address})

        assert %{address: [_]} = errors_on(changeset)
      end
    end

    test "replaces the key on each registration", %{owner: owner} do
      assert {:ok, %{key: first}} =
               Extensions.register(owner, @identifier, %{"address" => @address})

      assert {:ok, %{key: second}} =
               Extensions.register(owner, @identifier, %{"address" => @address})

      assert first != second
      assert {:ok, <<_::256>>} = Base.url_decode64(second, padding: false)
    end

    test "stores the key encrypted and keeps the ciphertext out of inspect", %{owner: owner} do
      {:ok, %{key: key}} = Extensions.register(owner, @identifier, %{"address" => @address})

      stored = Repo.get!(Extension, @identifier)
      refute stored.ciphertext =~ key
      refute inspect(stored) =~ stored.ciphertext
    end

    test "keeps a long address with its encoded base path", %{owner: owner} do
      address = "http://[::1]:65535/" <> String.duplicate("a", 2_049)

      assert {:ok, %{address: ^address}} =
               Extensions.register(owner, @identifier, %{"address" => address})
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
