<script lang="ts">
  import { untrack } from 'svelte'
  import { Alert, BlockStack, Button, Card, Page, PageHeader } from '../../design-system'
  import HttpForm from '../shared/HttpForm.svelte'
  import { focusWhenEnabled } from './focus'

  interface Props {
    email: string
    token: string
    confirmed: boolean
    signedIn: boolean
  }

  let { email, token, confirmed, signedIn }: Props = $props()

  const linkToken = untrack(() => token)
  let submitting = $state(false)

  const offerRememberMe = $derived(!confirmed || !signedIn)
  const primaryLabel = $derived(
    !confirmed ? 'Confirm and stay logged in' : signedIn ? 'Log in' : 'Keep me logged in on this device',
  )
  const submittingLabel = $derived(confirmed ? 'Logging in...' : 'Confirming...')

  const startSubmitting = () => setTimeout(() => (submitting = true))
</script>

<Page>
  <Card class="mx-auto w-full max-w-sm">
    <PageHeader title="Welcome {email}" centered />

    <HttpForm
      id={confirmed ? 'login_form' : 'confirmation_form'}
      action={confirmed ? '/users/log-in' : '/users/log-in?_action=confirmed'}
      onsubmit={startSubmitting}
      {@attach focusWhenEnabled}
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
</Page>
