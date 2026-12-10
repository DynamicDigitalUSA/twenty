-- Run only against the new service's database, after a restore and before the
-- server starts. Stops the copy from syncing mail, running active workflows,
-- or sending through a copied SMTP driver. Production is not a target.

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'core' AND table_name = 'messageChannel'
  ) THEN
    UPDATE core."messageChannel"
    SET "isSyncEnabled" = false
    WHERE "isSyncEnabled" IS TRUE;
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'core' AND table_name = 'calendarChannel'
  ) THEN
    UPDATE core."calendarChannel"
    SET "isSyncEnabled" = false
    WHERE "isSyncEnabled" IS TRUE;
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'core' AND table_name = 'workflowVersion'
  ) THEN
    UPDATE core."workflowVersion"
    SET status = 'DEACTIVATED'
    WHERE status = 'ACTIVE';
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'core' AND table_name = 'keyValuePair'
  ) THEN
    UPDATE core."keyValuePair"
    SET value = 'false'::jsonb
    WHERE type = 'CONFIG_VARIABLE'
      AND key IN (
        'MESSAGING_PROVIDER_GMAIL_ENABLED',
        'CALENDAR_PROVIDER_GOOGLE_ENABLED',
        'MESSAGING_PROVIDER_MICROSOFT_ENABLED',
        'CALENDAR_PROVIDER_MICROSOFT_ENABLED',
        'AUTH_GOOGLE_ENABLED',
        'AUTH_MICROSOFT_ENABLED'
      )
      AND "userId" IS NULL
      AND "workspaceId" IS NULL
      AND "deletedAt" IS NULL;

    UPDATE core."keyValuePair"
    SET value = '"LOGGER"'::jsonb
    WHERE type = 'CONFIG_VARIABLE'
      AND key = 'EMAIL_DRIVER'
      AND "userId" IS NULL
      AND "workspaceId" IS NULL
      AND "deletedAt" IS NULL;
  END IF;
END $$;
