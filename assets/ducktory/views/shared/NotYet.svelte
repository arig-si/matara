<script lang="ts">
  import { Alert, Link } from '../../design-system'

  let { missing, href }: { missing: string; href: string } = $props()
</script>

<Alert>
  Not on this page yet: {missing}.
  <Link {href}>Open today's page</Link>
</Alert>
