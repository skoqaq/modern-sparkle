import {
  Decrypter,
  Encrypter,
  generateHybridIdentity,
  identityToRecipient,
} from 'age-encryption';

const AGE_HEADER_PREFIX = Buffer.from('age-encryption.org/v1\n', 'utf8');
const DEFAULT_SCRYPT_WORK_FACTOR = 18;
const MAX_SCRYPT_WORK_FACTOR = 22;

export interface AgeKeyPair {
  identity: string;
  recipient: string;
}

export function isAgeEncrypted(data: Buffer | Uint8Array): boolean {
  if (data.length < AGE_HEADER_PREFIX.length) return false;
  const head = Buffer.from(data.buffer, data.byteOffset, AGE_HEADER_PREFIX.length);
  return head.equals(AGE_HEADER_PREFIX);
}

export async function generateAgePQIdentity(): Promise<AgeKeyPair> {
  const identity = await generateHybridIdentity();
  const recipient = await identityToRecipient(identity);
  return { identity, recipient };
}

export async function encryptAgePassphrase(
  plaintext: Buffer,
  passphrase: string,
  workFactor = DEFAULT_SCRYPT_WORK_FACTOR,
): Promise<Buffer> {
  if (!passphrase) {
    throw new Error('Passphrase is required for age encryption.');
  }
  if (
    !Number.isInteger(workFactor) ||
    workFactor < 1 ||
    workFactor > MAX_SCRYPT_WORK_FACTOR
  ) {
    throw new Error(`Invalid scrypt work factor: ${workFactor}`);
  }
  const encrypter = new Encrypter();
  encrypter.setPassphrase(passphrase);
  encrypter.setScryptWorkFactor(workFactor);
  const encrypted = await encrypter.encrypt(new Uint8Array(plaintext));
  return Buffer.from(encrypted);
}

export async function decryptAgePassphrase(
  ciphertext: Buffer,
  passphrase: string,
): Promise<Buffer> {
  if (!isAgeEncrypted(ciphertext)) {
    throw new Error('Data is not in age v1 format.');
  }
  if (!passphrase) {
    throw new Error('Backup is encrypted; a passphrase is required.');
  }
  const decrypter = new Decrypter();
  decrypter.addPassphrase(passphrase);
  try {
    const decrypted = await decrypter.decrypt(new Uint8Array(ciphertext));
    return Buffer.from(decrypted);
  } catch (err) {
    const detail = err instanceof Error ? err.message : String(err);
    throw new Error(`Incorrect backup passphrase or corrupt age payload: ${detail}`);
  }
}

export async function encryptAgeRecipient(
  plaintext: Buffer,
  recipient: string,
): Promise<Buffer> {
  const trimmed = recipient.trim();
  if (!trimmed) {
    throw new Error('Recipient is required for age encryption.');
  }
  const encrypter = new Encrypter();
  encrypter.addRecipient(trimmed);
  const encrypted = await encrypter.encrypt(new Uint8Array(plaintext));
  return Buffer.from(encrypted);
}

export async function decryptAgeIdentity(
  ciphertext: Buffer,
  identity: string,
): Promise<Buffer> {
  if (!isAgeEncrypted(ciphertext)) {
    throw new Error('Data is not in age v1 format.');
  }
  const trimmed = identity.trim();
  if (!trimmed) {
    throw new Error('Backup is encrypted; an identity is required.');
  }
  const decrypter = new Decrypter();
  decrypter.addIdentity(trimmed);
  try {
    const decrypted = await decrypter.decrypt(new Uint8Array(ciphertext));
    return Buffer.from(decrypted);
  } catch (err) {
    const detail = err instanceof Error ? err.message : String(err);
    throw new Error(`Incorrect backup identity or corrupt age payload: ${detail}`);
  }
}
