import { TextInput } from '@mantine/core';

import { addressNameOf, typedAddressName } from './emailTrigger';

interface Props {
  value: string;
  onChange: (value: string) => void;
}

export function AddressNameInput({ value, onChange }: Props) {
  const name = addressNameOf(value);

  return (
    <TextInput
      label="Address name (optional)"
      placeholder="deck-review"
      value={value}
      onChange={(e) => onChange(typedAddressName(e.currentTarget.value))}
      inputWrapperOrder={['label', 'input', 'description']}
      description={
        name
          ? `The address will be ${name}- and 10 random characters, so nobody can guess it.`
          : 'Without a name the address is 16 random characters. Nobody can guess it either way.'
      }
    />
  );
}
