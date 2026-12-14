<script lang="ts">
  import { BlockStack, ButtonLink, Card, PageHeader } from '../../design-system'
  import FrontDoor from '../shared/FrontDoor.svelte'
  import { navigate } from '../shared/links'

  interface Props {
    signedIn: boolean
    floorsHref: string
    ordersHref: string
    logInHref: string
  }

  let { signedIn, floorsHref, ordersHref, logInHref }: Props = $props()
</script>

<FrontDoor>
  <Card class="mx-auto w-full max-w-sm">
    <PageHeader title="Welcome to Ducktory" description="Browse Floors and watch Work Orders progress through their Stations." centered />
    <BlockStack gap="small">
      {#if signedIn}
        <ButtonLink {...navigate(floorsHref)}>Browse Floors</ButtonLink>
        <ButtonLink {...navigate(ordersHref)} variant="outline">View Work Orders</ButtonLink>
      {:else}
        <ButtonLink {...navigate(logInHref)}>Log in</ButtonLink>
      {/if}
    </BlockStack>
  </Card>
</FrontDoor>
