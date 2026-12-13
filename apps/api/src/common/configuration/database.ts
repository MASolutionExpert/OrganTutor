import { registerAs } from "@nestjs/config";
import { type Static, Type } from "@sinclair/typebox";

import { configValidator } from "../../utils/configValidator";

const schema = Type.Object({
  urlApp: Type.String(),
  urlAdmin: Type.String(),
});

type DatabaseConfig = Static<typeof schema>;

const validateDatabaseConfig = configValidator(schema);

export default registerAs("database", (): DatabaseConfig => {
  const fallbackUrl = process.env.DATABASE_URL;
  const isProduction = process.env.NODE_ENV === "production";

  // In production the runtime role must not be the table owner. When both URLs
  // fall back to DATABASE_URL the app connects as the owner, and Postgres skips
  // row level security for owners, so tenant isolation would be silently off.
  if (isProduction && (!process.env.LMS_DATABASE_URL || !process.env.MIGRATOR_DATABASE_URL)) {
    throw new Error(
      "LMS_DATABASE_URL and MIGRATOR_DATABASE_URL are required when NODE_ENV=production. " +
        "The runtime connection must use a non-owner role (NOBYPASSRLS) so row level security applies.",
    );
  }

  const values = {
    urlApp: process.env.LMS_DATABASE_URL || fallbackUrl,
    urlAdmin: process.env.MIGRATOR_DATABASE_URL || fallbackUrl,
  };

  return validateDatabaseConfig(values);
});
