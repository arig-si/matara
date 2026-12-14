<script lang="ts">
  import { onMount } from 'svelte'
  import {
    Alert,
    BlockStack,
    Button,
    Card,
    Field,
    FieldLabel,
    FieldSet,
    Input,
    Link,
    PageHeader,
    PasswordInput,
    Separator,
  } from '../../design-system'
  import FrontDoor from '../shared/FrontDoor.svelte'
  import HttpForm from '../shared/HttpForm.svelte'

  interface Props {
    email: string
    signedIn: boolean
    logInAction: string
    emailLogIn: boolean
    mailboxHref: string | null
    onSendLink: (email: string) => void
  }

  let { email, signedIn, logInAction, emailLogIn, mailboxHref, onSendLink }: Props = $props()

  let ready = $state(false)

  onMount(() => {
    ready = true
  })

  function sendLink(event: SubmitEvent) {
    event.preventDefault()
    onSendLink(String(new FormData(event.currentTarget as HTMLFormElement).get('user[email]') ?? ''))
  }
</script>

{#snippet arrow()}<span aria-hidden="true">→</span>{/snippet}

<FrontDoor>
  <Card class="mx-auto w-full max-w-sm">
    <PageHeader
      title="Log in"
      description={signedIn ? 'You need to reauthenticate to perform sensitive actions on your account.' : undefined}
      centered
    />

    <HttpForm action={logInAction} id="login_form_password">
      <BlockStack>
        <Field>
          <FieldLabel>Email</FieldLabel>
          <Input type="email" name="user[email]" defaultValue={email} readonly={signedIn} autocomplete="username" spellcheck="false" required autofocus />
        </Field>
        <Field>
          <FieldLabel>Password</FieldLabel>
          <PasswordInput name="user[password]" autocomplete="current-password" required />
        </Field>
        <Button type="submit" name="user[remember_me]" value="true" class="w-full">
          Log in and stay logged in {@render arrow()}
        </Button>
        <Button type="submit" variant="outline" class="w-full">Log in only this time</Button>
      </BlockStack>
    </HttpForm>

    {#if emailLogIn}
      <Separator label="or" />

      <form id="login_form_magic" onsubmit={sendLink}>
        <FieldSet disabled={!ready}>
          <BlockStack>
            <Field>
              <FieldLabel>Email</FieldLabel>
              <Input type="email" name="user[email]" defaultValue={email} readonly={signedIn} autocomplete="username" spellcheck="false" required />
            </Field>
            <Button type="submit" class="w-full">Log in with email {@render arrow()}</Button>
          </BlockStack>
        </FieldSet>
      </form>
    {/if}

    {#if mailboxHref}
      <Alert title="Development mailbox">
        <Link href={mailboxHref}>View sign-in emails</Link>
      </Alert>
    {/if}
  </Card>
</FrontDoor>
