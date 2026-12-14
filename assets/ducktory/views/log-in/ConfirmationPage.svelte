<script lang="ts">
  import Confirmation from './Confirmation.svelte'

  interface Props {
    email: string
    token: string
    confirmed: boolean
    signedIn: boolean
    logInAction: string
  }

  let { email, token, confirmed, signedIn, logInAction }: Props = $props()
</script>

<Confirmation {email} {token} {confirmed} {signedIn} {logInAction} />
