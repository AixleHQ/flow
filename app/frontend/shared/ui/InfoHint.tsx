import { Tooltip } from '@mantine/core';
import { IconInfoCircle } from '@tabler/icons-react';
import { useEffect, useRef, useState } from 'react';

interface InfoHintProps {
  label: string;
  size?: number;
  className?: string;
}

// The tooltip is controlled so a tap keeps it open. Mantine's own touch handling closes it on the
// pointerleave/mouseleave that follows a tap. Mouse: hover. Keyboard: focus. Touch: tap to open,
// tap anywhere else to close.
export function InfoHint({ label, size = 11, className }: InfoHintProps) {
  const [opened, setOpened] = useState(false);
  const triggerRef = useRef<HTMLSpanElement>(null);
  const pointerType = useRef<string>('');

  useEffect(() => {
    if (!opened) return undefined;
    const closeOnOutsidePress = (event: PointerEvent) => {
      if (!triggerRef.current?.contains(event.target as Node)) setOpened(false);
    };
    document.addEventListener('pointerdown', closeOnOutsidePress);
    return () => document.removeEventListener('pointerdown', closeOnOutsidePress);
  }, [opened]);

  return (
    <Tooltip label={label} multiline maw={260} withArrow opened={opened}>
      <span
        ref={triggerRef}
        className={className}
        tabIndex={0}
        role="img"
        aria-label={label}
        // position + z-index lift the icon above the Switch's overlaid <input>, which would otherwise take the pointer.
        style={{
          display: 'inline-flex',
          alignItems: 'center',
          color: 'var(--text-3)',
          cursor: 'help',
          position: 'relative',
          zIndex: 1,
        }}
        onPointerDown={(event) => {
          pointerType.current = event.pointerType;
        }}
        onPointerEnter={(event) => {
          if (event.pointerType === 'mouse') setOpened(true);
        }}
        onPointerLeave={(event) => {
          if (event.pointerType === 'mouse') setOpened(false);
        }}
        // The icon sits inside <label> of Switch/Radio fields: without this, a click toggles the control.
        onClick={(event) => {
          event.preventDefault();
          if (pointerType.current === 'touch' || pointerType.current === 'pen') setOpened(true);
        }}
        onFocus={() => {
          if (pointerType.current !== 'touch' && pointerType.current !== 'pen') setOpened(true);
        }}
        onBlur={() => {
          pointerType.current = '';
          setOpened(false);
        }}
        onKeyDown={(event) => {
          if (event.key === 'Escape') setOpened(false);
        }}
      >
        <IconInfoCircle size={size} />
      </span>
    </Tooltip>
  );
}
