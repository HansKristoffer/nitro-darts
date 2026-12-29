import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import { Platform } from 'nitro-ui-core'
import { SymbolIconView } from '@hanskristoffer/nitro-ui'
import { Text } from '@nucss/nitro-ui'

export interface ActionButtonProps {
  label: string
  onPress: () => void
  variant?: 'primary' | 'emerald' | 'cyan' | 'secondary' | 'danger' | 'active' | 'ghost'
  size?: 'sm' | 'md' | 'lg'
  icon?: string
  disabled?: boolean
  className?: string
}

const VARIANT_CLASSES: Record<NonNullable<ActionButtonProps['variant']>, string> = {
  primary: 'bg-gold border-gold',
  emerald: 'bg-success border-success',
  cyan: 'bg-accent border-accent',
  secondary: 'bg-surface-secondary border-border',
  danger: 'bg-danger-soft border-danger',
  active: 'bg-success-soft border-success',
  ghost: 'bg-transparent border-border',
}

const TEXT_CLASSES: Record<NonNullable<ActionButtonProps['variant']>, string> = {
  primary: 'text-background font-bold',
  emerald: 'text-background font-bold',
  cyan: 'text-background font-bold',
  secondary: 'text-foreground font-semibold',
  danger: 'text-danger font-semibold',
  active: 'text-success font-semibold',
  ghost: 'text-muted font-semibold',
}

const ICON_COLORS: Record<NonNullable<ActionButtonProps['variant']>, string> = {
  primary: '#100e22',
  emerald: '#100e22',
  cyan: '#100e22',
  secondary: '#fffaee',
  danger: '#ff7584',
  active: '#44ebbd',
  ghost: '#bab5d2',
}

const SIZE_CLASSES: Record<NonNullable<ActionButtonProps['size']>, string> = {
  sm: 'min-h-10 rounded-xl px-3 py-1.5 gap-1.5',
  md: 'min-h-11 rounded-xl px-4 py-2.5 gap-2',
  lg: 'min-h-12 rounded-2xl px-5 py-3.5 gap-2.5',
}

const TEXT_SIZE_CLASSES: Record<NonNullable<ActionButtonProps['size']>, string> = {
  sm: 'text-xs',
  md: 'text-sm',
  lg: 'text-base',
}

export function ActionButton({
  label,
  onPress,
  variant = 'secondary',
  size = 'md',
  icon,
  disabled = false,
  className,
}: ActionButtonProps) {
  return (
    <Pressable
      onPress={onPress}
      disabled={disabled}
      disabledClassName="opacity-40"
      className={cn(
        'flex btn-press flex-row border items-center justify-center',
        VARIANT_CLASSES[variant],
        SIZE_CLASSES[size],
        className
      )}
    >
      {icon && Platform.OS === 'ios' ? (
        <SymbolIconView
          name={icon}
          size={size === 'lg' ? 18 : size === 'sm' ? 13 : 15}
          color={ICON_COLORS[variant]}
          layout={{
            width: size === 'lg' ? 18 : size === 'sm' ? 14 : 16,
            height: size === 'lg' ? 18 : size === 'sm' ? 14 : 16,
          }}
        />
      ) : null}
      <Text numberOfLines={1} className={cn(TEXT_SIZE_CLASSES[size], TEXT_CLASSES[variant])}>
        {label}
      </Text>
    </Pressable>
  )
}
