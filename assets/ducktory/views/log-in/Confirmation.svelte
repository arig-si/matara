<script lang="ts">
  import { untrack } from 'svelte'
  import { Alert, BlockStack, Button, Card, PageHeader } from '../../design-system'
  import FrontDoor from '../shared/FrontDoor.svelte'
  import HttpForm from '../shared/HttpForm.svelte'

  interface Props {
    email: string
    token: string
    confirmed: boolean
    signedIn: boolean
    logInAction: string
  }

  let { email, token, confirmed, signedIn, logInAction }: Props = $props()

  const linkToken = untrack(() => token)
  let submitting = $state(false)

  const offerRememberMe = $derived(!confirmed || !signedIn)
  const primaryLabel = $derived(
    !confirmed ? 'Confirm and stay logged in' : signedIn ? 'Log in' : 'Keep me logged in on this device',
  )
  const submittingLabel = $derived(confirmed ? 'Logging in...' : 'Confirming...')

  const startSubmitting = () => setTimeout(() => (submitting = true))
</script>

<FrontDoor>
  <Card class="mx-auto w-full max-w-sm">
    <PageHeader title="Welcome" description={email} centered />

    <HttpForm
      id={confirmed ? 'login_form' : 'confirmation_form'}
      action={confirmed ? logInAction : `${logInAction}?_action=confirmed`}
      onsubmit={startSubmitting}
    >
      <input type="hidden" name="user[token]" value={linkToken} />
      <BlockStack gap="small">
        <Button
          type="submit"
          name={offerRememberMe ? 'user[remember_me]' : undefined}
          value={offerRememberMe ? 'true' : undefined}
          disabled={submitting}
          class="w-full"
          autofocus
        >
          {submitting ? submittingLabel : primaryLabel}
        </Button>
        {#if offerRememberMe}
          <Button type="submit" variant="outline" disabled={submitting} class="w-full">
            {submitting ? submittingLabel : confirmed ? 'Log me in only this time' : 'Confirm and log in only this time'}
          </Button>
        {/if}
      </BlockStack>
    </HttpForm>

    {#if !confirmed}
      <Alert>You can set a password in your account settings.</Alert>
    {/if}
  </Card>
</FrontDoor>
