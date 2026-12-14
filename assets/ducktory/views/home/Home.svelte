<script lang="ts">
  import { ButtonLink, InlineStack, Page } from '../../design-system'
  import { navigate } from '../shared/links'

  interface Props {
    floorsHref: string
    ordersHref: string
  }

  let { floorsHref, ordersHref }: Props = $props()
</script>

<Page>
  <InlineStack>
    <ButtonLink {...navigate(floorsHref)}>Browse Floors</ButtonLink>
    <ButtonLink {...navigate(ordersHref)} variant="outline">View Work Orders</ButtonLink>
  </InlineStack>
</Page>
