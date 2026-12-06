-- protobase:id 21578096-6677-495e-8dc1-73b2e6af0e89
-- protobase:version 0.139.0
-- protobase:steps auth=8 two_factor=1 passkeys=2 sign_in_policy=1 staff_sign_in=2
-- protobase:modules {"limits":{"lastStep":2,"replaceables":{}}}
-- protobase:model e73606fbdbc486f9dab295c0ba9a7ed311da5a53dd1c519f44f80eb871b78215
-- Written by `protobase migration` from the config and protobase.snapshot.json; applied with the project's other migrations.

-- The auth schema changes this version of Protobase needs.
-- auth 6 drop_version_record: The drop of the former record of versions, which auth_steps replaced.
do $step$ begin
if not exists (select from "auth"."auth_steps" where "module" = 'auth' and "step" = 6 and "target" = 'auth') then
execute $statement$drop table if exists "auth"."auth_migrations"$statement$;
execute $statement$insert into "auth"."auth_steps" ("module", "step", "target", "applied_at") values ('auth', 6, 'auth', now())$statement$;
end if;
end $step$;

-- auth 7 token_revocations: The token revocations, and the triggers that write them as sessions end and users change.
do $step$ begin
if not exists (select from "auth"."auth_steps" where "module" = 'auth' and "step" = 7 and "target" = 'auth') then
execute $statement$create table "auth"."token_revocation" (
  id bigint generated always as identity primary key,
  "user_id" text not null,
  "session_id" text,
  "rev" bigint not null,
  "revoked_at" timestamptz not null,
  "visible_since" timestamptz
)$statement$;
execute $statement$create index "token_revocation_visible_since_idx" on "auth"."token_revocation" ("visible_since")$statement$;
execute $statement$create table "auth"."token_revision" (
  id text primary key,
  "rev" bigint not null
)$statement$;
execute $statement$create function "auth"."token_revocation_revoke"(users text[], sessions text[]) returns void language plpgsql as $$
declare
  attempt integer := 0;
begin
  if cardinality(users) = 0 then
    return;
  end if;
  loop
    begin
      with raised as (
        insert into "auth"."token_revision" (id, "rev")
          select raising.id, 1 from (select distinct one.user_id as id from unnest(users) as one (user_id)) as raising order by raising.id
        on conflict (id) do update set "rev" = "auth"."token_revision"."rev" + 1
        -- Named with the table, as a column may have the name of one of this function's variables.
        returning "auth"."token_revision".id, "auth"."token_revision"."rev" as rev
      )
      insert into "auth"."token_revocation" ("user_id", "session_id", "rev", "revoked_at")
        select one.user_id, one.session_id, raised.rev, pg_catalog.clock_timestamp() from unnest(users, sessions) as one (user_id, session_id) join raised on raised.id = one.user_id;
      exit;
    exception when deadlock_detected or serialization_failure then
      attempt := attempt + 1;
      if attempt >= 5 then
        raise;
      end if;
      -- The transaction this one gave way to takes the rows first.
      perform pg_catalog.pg_sleep(0.1 * attempt);
    end;
  end loop;
end
$$$statement$;
execute $statement$create function "auth"."token_revocation_session_ended"() returns trigger language plpgsql as $$
begin
  perform "auth"."token_revocation_revoke"(revoked.users, revoked.sessions) from (select coalesce(array_agg(one.user_id), '{}') as users, coalesce(array_agg(one.session_id), '{}') as sessions from (select ended."user_id"::text, ended.id::text from ended) as one (user_id, session_id)) as revoked;
  return null;
end
$$$statement$;
execute $statement$create trigger "token_revocation_session_ended" after delete on "auth"."session" referencing old table as ended for each statement execute function "auth"."token_revocation_session_ended"()$statement$;
execute $statement$create function "auth"."token_revocation_user_changed"() returns trigger language plpgsql as $$
begin
  perform "auth"."token_revocation_revoke"(revoked.users, revoked.sessions) from (select coalesce(array_agg(one.user_id), '{}') as users, coalesce(array_agg(one.session_id), '{}') as sessions from (select changed.id::text, null::text from was join changed on changed.id = was.id
    where was."role" is distinct from changed."role" or was."banned" is distinct from changed."banned" or was."ban_expires" is distinct from changed."ban_expires") as one (user_id, session_id)) as revoked;
  return null;
end
$$$statement$;
execute $statement$create trigger "token_revocation_user_changed" after update on "auth"."user" referencing old table as was new table as changed for each statement execute function "auth"."token_revocation_user_changed"()$statement$;
execute $statement$create function "auth"."token_revocation_users_deleted"() returns trigger language plpgsql as $$
begin
  perform "auth"."token_revocation_revoke"(revoked.users, revoked.sessions) from (select coalesce(array_agg(one.user_id), '{}') as users, coalesce(array_agg(one.session_id), '{}') as sessions from (select gone.id::text, null::text from gone) as one (user_id, session_id)) as revoked;
  return null;
end
$$$statement$;
execute $statement$create trigger "token_revocation_users_deleted" after delete on "auth"."user" referencing old table as gone for each statement execute function "auth"."token_revocation_users_deleted"()$statement$;
execute $statement$insert into "auth"."auth_steps" ("module", "step", "target", "applied_at") values ('auth', 7, 'auth', now())$statement$;
end if;
end $step$;

-- auth 8 organization_revocations: The token revocations by organization, and the trigger that writes them as organizations are deleted.
do $step$ begin
if not exists (select from "auth"."auth_steps" where "module" = 'auth' and "step" = 8 and "target" = 'auth') then
execute $statement$alter table "auth"."token_revocation" alter column "user_id" drop not null$statement$;
execute $statement$alter table "auth"."token_revocation" alter column "rev" drop not null$statement$;
execute $statement$alter table "auth"."token_revocation" add column "organization_id" text$statement$;
execute $statement$insert into "auth"."auth_steps" ("module", "step", "target", "applied_at") values ('auth', 8, 'auth', now())$statement$;
end if;
end $step$;

-- The rate limits and single-use keys every process serving the app shares.
-- The takes table and its index.
create schema if not exists "limits";

create table if not exists "limits"."takes" (
  "key" bytea primary key,
  "count" integer not null,
  "expires_at" timestamptz not null
);

create index if not exists "takes_expires_at" on "limits"."takes" ("expires_at");

-- The single-use table and its index.
create table if not exists "limits"."single_use" (
  "key" bytea primary key,
  "value" jsonb,
  "expires_at" timestamptz not null
);

create index if not exists "single_use_expires_at" on "limits"."single_use" ("expires_at");

-- protobase:record 21578096-6677-495e-8dc1-73b2e6af0e89
-- The row that records this migration as applied, which the server reads at startup.
create schema if not exists migrations;
create table if not exists migrations.history (
  id text primary key,
  number integer,
  name text not null,
  protobase_version text not null,
  model jsonb not null,
  model_hash text not null,
  physical jsonb not null,
  additive boolean,
  sql_hash text,
  applied_at timestamptz not null default clock_timestamp(),
  completed_at timestamptz
);
create index if not exists history_applied_at on migrations.history (applied_at);
alter table migrations.history add column if not exists decisions jsonb, add column if not exists after_sql text;
insert into migrations.history (id, number, name, protobase_version, model, model_hash, physical, decisions, additive, sql_hash, completed_at, after_sql) select '21578096-6677-495e-8dc1-73b2e6af0e89', 9, '009_auth_limits', '0.139.0', '{"auth":{"schema":"auth","ids":"text","userKeyTable":null,"userMetadata":null,"scopedTablesCarryOrganization":true,"modules":{"auth":{"lastStep":8,"tables":{"user":{"name":"user","scope":"global","columns":{"name":"name","email":"email","email_verified":"email_verified","image":"image","created_at":"created_at","updated_at":"updated_at","role":"role","banned":"banned","ban_reason":"ban_reason","ban_expires":"ban_expires","last_role":"last_role","email_confirmed_at":"email_confirmed_at","two_factor_enabled":"two_factor_enabled"},"indexes":{"user_active_admin_idx":"user_active_admin_idx","user_created_at_id_idx":"user_created_at_id_idx","user_name_id_idx":"user_name_id_idx","user_name_trgm_idx":"user_name_trgm_idx"}},"session":{"name":"session","scope":"global","columns":{"expires_at":"expires_at","token":"token","created_at":"created_at","updated_at":"updated_at","ip_address":"ip_address","user_agent":"user_agent","user_id":"user_id","impersonated_by":"impersonated_by","active_role":"active_role"},"indexes":{"session_user_id_idx":"session_user_id_idx"}},"account":{"name":"account","scope":"global","columns":{"account_id":"account_id","provider_id":"provider_id","user_id":"user_id","access_token":"access_token","refresh_token":"refresh_token","id_token":"id_token","access_token_expires_at":"access_token_expires_at","refresh_token_expires_at":"refresh_token_expires_at","scope":"scope","password":"password","created_at":"created_at","updated_at":"updated_at","single_subject_user_id":"single_subject_user_id"},"indexes":{"account_user_id_idx":"account_user_id_idx","account_provider_id_account_id_uidx":"account_provider_id_account_id_uidx","account_provider_id_single_subject_user_id_uidx":"account_provider_id_single_subject_user_id_uidx"}},"verification":{"name":"verification","scope":"global","columns":{"identifier":"identifier","value":"value","expires_at":"expires_at","created_at":"created_at","updated_at":"updated_at"},"indexes":{"verification_identifier_idx":"verification_identifier_idx","verification_identifier_pattern_idx":"verification_identifier_pattern_idx"}},"jwks":{"name":"jwks","scope":"global","columns":{"public_key":"public_key","private_key":"private_key","created_at":"created_at","expires_at":"expires_at","alg":"alg","crv":"crv"},"indexes":{}},"token_revocation":{"name":"token_revocation","scope":"global","columns":{"user_id":"user_id","session_id":"session_id","organization_id":"organization_id","revoked_at":"revoked_at","rev":"rev","visible_since":"visible_since"},"indexes":{"token_revocation_visible_since_idx":"token_revocation_visible_since_idx"}},"token_revision":{"name":"token_revision","scope":"global","columns":{"rev":"rev"},"indexes":{}},"auth_steps":{"name":"auth_steps","scope":"global","columns":{"module":"module","step":"step","target":"target","applied_at":"applied_at"},"indexes":{}}}},"two_factor":{"lastStep":1,"tables":{"two_factor":{"name":"two_factor","scope":"global","columns":{"secret":"secret","backup_codes":"backup_codes","user_id":"user_id","verified":"verified","failed_verification_count":"failed_verification_count","locked_until":"locked_until"},"indexes":{"two_factor_secret_idx":"two_factor_secret_idx","two_factor_user_id_idx":"two_factor_user_id_idx"}}}},"passkeys":{"lastStep":2,"tables":{"passkey":{"name":"passkey","scope":"global","columns":{"name":"name","public_key":"public_key","user_id":"user_id","credential_id":"credential_id","counter":"counter","device_type":"device_type","backed_up":"backed_up","transports":"transports","created_at":"created_at","aaguid":"aaguid","rp_id":"rp_id"},"indexes":{"passkey_user_id_idx":"passkey_user_id_idx","passkey_credential_id_idx":"passkey_credential_id_idx","passkey_rp_id_idx":"passkey_rp_id_idx"}}}},"sign_in_policy":{"lastStep":1,"tables":{"sign_in_policy":{"name":"sign_in_policy","scope":"global","columns":{"password":"password","email_code":"email_code","passkey":"passkey","two_factor":"two_factor","staff_access":"staff_access","platform_sign_in":"platform_sign_in","created_at":"created_at","created_by":"created_by"},"indexes":{}}}},"staff_sign_in":{"lastStep":2,"tables":{"staff_sign_in":{"name":"staff_sign_in","scope":"global","columns":{"user_id":"user_id","user_email":"user_email","staff":"staff","staff_name":"staff_name","staff_subject":"staff_subject","issuer":"issuer","reason":"reason","session_id":"session_id","started_at":"started_at","expires_at":"expires_at","ended_at":"ended_at"},"indexes":{"staff_sign_in_session_id_idx":"staff_sign_in_session_id_idx","staff_sign_in_started_at_idx":"staff_sign_in_started_at_idx"}}}}}},"modules":{"limits":{"lastStep":2,"replaceables":{}}}}'::jsonb, 'e73606fbdbc486f9dab295c0ba9a7ed311da5a53dd1c519f44f80eb871b78215', '{"auth":["auth","auth.account","auth.account.access_token","auth.account.access_token_expires_at","auth.account.account_id","auth.account.created_at","auth.account.id","auth.account.id_token","auth.account.password","auth.account.provider_id","auth.account.refresh_token","auth.account.refresh_token_expires_at","auth.account.scope","auth.account.single_subject_user_id","auth.account.updated_at","auth.account.user_id","auth.account_provider_id_account_id_uidx","auth.account_provider_id_single_subject_user_id_uidx","auth.account_user_id_idx","auth.auth_steps","auth.auth_steps.applied_at","auth.auth_steps.id","auth.auth_steps.module","auth.auth_steps.step","auth.auth_steps.target","auth.jwks","auth.jwks.alg","auth.jwks.created_at","auth.jwks.crv","auth.jwks.expires_at","auth.jwks.id","auth.jwks.private_key","auth.jwks.public_key","auth.passkey","auth.passkey.aaguid","auth.passkey.backed_up","auth.passkey.counter","auth.passkey.created_at","auth.passkey.credential_id","auth.passkey.device_type","auth.passkey.id","auth.passkey.name","auth.passkey.public_key","auth.passkey.rp_id","auth.passkey.transports","auth.passkey.user_id","auth.passkey_credential_id_idx","auth.passkey_rp_id_idx","auth.passkey_user_id_idx","auth.session","auth.session.active_role","auth.session.created_at","auth.session.expires_at","auth.session.id","auth.session.impersonated_by","auth.session.ip_address","auth.session.token","auth.session.updated_at","auth.session.user_agent","auth.session.user_id","auth.session_user_id_idx","auth.sign_in_policy","auth.sign_in_policy.created_at","auth.sign_in_policy.created_by","auth.sign_in_policy.email_code","auth.sign_in_policy.id","auth.sign_in_policy.passkey","auth.sign_in_policy.password","auth.sign_in_policy.platform_sign_in","auth.sign_in_policy.staff_access","auth.sign_in_policy.two_factor","auth.staff_sign_in","auth.staff_sign_in.ended_at","auth.staff_sign_in.expires_at","auth.staff_sign_in.id","auth.staff_sign_in.issuer","auth.staff_sign_in.reason","auth.staff_sign_in.session_id","auth.staff_sign_in.staff","auth.staff_sign_in.staff_name","auth.staff_sign_in.staff_subject","auth.staff_sign_in.started_at","auth.staff_sign_in.user_email","auth.staff_sign_in.user_id","auth.staff_sign_in_session_id_idx","auth.staff_sign_in_started_at_idx","auth.token_revision","auth.token_revision.id","auth.token_revision.rev","auth.token_revocation","auth.token_revocation.id","auth.token_revocation.organization_id","auth.token_revocation.rev","auth.token_revocation.revoked_at","auth.token_revocation.session_id","auth.token_revocation.user_id","auth.token_revocation.visible_since","auth.token_revocation_visible_since_idx","auth.two_factor","auth.two_factor.backup_codes","auth.two_factor.failed_verification_count","auth.two_factor.id","auth.two_factor.locked_until","auth.two_factor.secret","auth.two_factor.user_id","auth.two_factor.verified","auth.two_factor_secret_idx","auth.two_factor_user_id_idx","auth.user","auth.user.ban_expires","auth.user.ban_reason","auth.user.banned","auth.user.created_at","auth.user.email","auth.user.email_confirmed_at","auth.user.email_verified","auth.user.id","auth.user.image","auth.user.last_role","auth.user.name","auth.user.role","auth.user.two_factor_enabled","auth.user.updated_at","auth.user_active_admin_idx","auth.user_created_at_id_idx","auth.user_name_id_idx","auth.user_name_trgm_idx","auth.verification","auth.verification.created_at","auth.verification.expires_at","auth.verification.id","auth.verification.identifier","auth.verification.updated_at","auth.verification.value","auth.verification_identifier_idx","auth.verification_identifier_pattern_idx"]}'::jsonb, '{"modules":{"kept":[{"module":"mail_senders","step":5,"tables":{"mail_sender":{"name":"mail_sender","scope":"global","columns":{"user_id":"user_id","address":"address","name":"name","shared":"shared","shared_at":"shared_at","signature":"signature","is_default":"is_default","created_at":"created_at","connection_id":"connection_id","address_key":"address_key","typed_at":"typed_at","listed_at":"listed_at","provider_state":"provider_state","provider_state_read_at":"provider_state_read_at","removed_at":"removed_at"},"indexes":{"mail_sender_default_idx":"mail_sender_default_idx","mail_sender_shared_idx":"mail_sender_shared_idx","mail_sender_connection_address_uidx":"mail_sender_connection_address_uidx","mail_sender_user_address_idx":"mail_sender_user_address_idx","mail_sender_shared_at_idx":"mail_sender_shared_at_idx"}},"mail_sender_verification":{"name":"mail_sender_verification","scope":"global","columns":{"sender_id":"sender_id","verifier":"verifier","state":"state","secret_hash":"secret_hash","created_at":"created_at","expires_at":"expires_at","next_check_at":"next_check_at","settled_at":"settled_at","valid_until":"valid_until","error_code":"error_code","error":"error"},"indexes":{"mail_sender_verification_pending_uidx":"mail_sender_verification_pending_uidx","mail_sender_verification_secret_uidx":"mail_sender_verification_secret_uidx","mail_sender_verification_due_idx":"mail_sender_verification_due_idx","mail_sender_verification_expiry_idx":"mail_sender_verification_expiry_idx","mail_sender_verification_sender_idx":"mail_sender_verification_sender_idx"}}}},{"module":"mcp","step":1,"tables":{"oauth_client":{"name":"oauth_client","scope":"global","columns":{"client_id":"client_id","client_secret":"client_secret","client_discovery_id":"client_discovery_id","disabled":"disabled","skip_consent":"skip_consent","enable_end_session":"enable_end_session","subject_type":"subject_type","scopes":"scopes","client_credentials_scopes":"client_credentials_scopes","user_id":"user_id","created_at":"created_at","updated_at":"updated_at","name":"name","uri":"uri","icon":"icon","contacts":"contacts","tos":"tos","policy":"policy","software_id":"software_id","software_version":"software_version","software_statement":"software_statement","redirect_uris":"redirect_uris","post_logout_redirect_uris":"post_logout_redirect_uris","backchannel_logout_uri":"backchannel_logout_uri","backchannel_logout_session_required":"backchannel_logout_session_required","token_endpoint_auth_method":"token_endpoint_auth_method","application_type":"application_type","jwks":"jwks","jwks_uri":"jwks_uri","grant_types":"grant_types","response_types":"response_types","require_pkce":"require_pkce","dpop_bound_access_tokens":"dpop_bound_access_tokens","reference_id":"reference_id","metadata":"metadata"},"indexes":{"oauth_client_user_id_idx":"oauth_client_user_id_idx"}},"oauth_resource":{"name":"oauth_resource","scope":"global","columns":{"identifier":"identifier","name":"name","access_token_ttl":"access_token_ttl","refresh_token_ttl":"refresh_token_ttl","signing_algorithm":"signing_algorithm","signing_key_id":"signing_key_id","allowed_scopes":"allowed_scopes","custom_claims":"custom_claims","dpop_bound_access_tokens_required":"dpop_bound_access_tokens_required","disabled":"disabled","created_at":"created_at","updated_at":"updated_at","policy_version":"policy_version","metadata":"metadata"},"indexes":{}},"oauth_client_resource":{"name":"oauth_client_resource","scope":"global","columns":{"client_id":"client_id","resource_id":"resource_id","metadata":"metadata","created_at":"created_at"},"indexes":{"oauth_client_resource_client_id_idx":"oauth_client_resource_client_id_idx","oauth_client_resource_resource_id_idx":"oauth_client_resource_resource_id_idx","oauth_client_resource_client_id_resource_id_uidx":"oauth_client_resource_client_id_resource_id_uidx"}},"oauth_refresh_token":{"name":"oauth_refresh_token","scope":"global","columns":{"token":"token","client_id":"client_id","session_id":"session_id","user_id":"user_id","reference_id":"reference_id","authorization_code_id":"authorization_code_id","resources":"resources","requested_user_info_claims":"requested_user_info_claims","expires_at":"expires_at","created_at":"created_at","revoked":"revoked","rotated_at":"rotated_at","rotation_replay_response":"rotation_replay_response","rotation_replay_expires_at":"rotation_replay_expires_at","auth_time":"auth_time","confirmation":"confirmation","scopes":"scopes"},"indexes":{"oauth_refresh_token_client_id_idx":"oauth_refresh_token_client_id_idx","oauth_refresh_token_session_id_idx":"oauth_refresh_token_session_id_idx","oauth_refresh_token_user_id_idx":"oauth_refresh_token_user_id_idx","oauth_refresh_token_authorization_code_id_idx":"oauth_refresh_token_authorization_code_id_idx"}},"oauth_access_token":{"name":"oauth_access_token","scope":"global","columns":{"token":"token","client_id":"client_id","session_id":"session_id","user_id":"user_id","reference_id":"reference_id","authorization_code_id":"authorization_code_id","resources":"resources","requested_user_info_claims":"requested_user_info_claims","refresh_id":"refresh_id","expires_at":"expires_at","created_at":"created_at","revoked":"revoked","confirmation":"confirmation","scopes":"scopes"},"indexes":{"oauth_access_token_client_id_idx":"oauth_access_token_client_id_idx","oauth_access_token_session_id_idx":"oauth_access_token_session_id_idx","oauth_access_token_user_id_idx":"oauth_access_token_user_id_idx","oauth_access_token_authorization_code_id_idx":"oauth_access_token_authorization_code_id_idx","oauth_access_token_refresh_id_idx":"oauth_access_token_refresh_id_idx"}},"oauth_consent":{"name":"oauth_consent","scope":"global","columns":{"client_id":"client_id","user_id":"user_id","reference_id":"reference_id","resources":"resources","requested_user_info_claims":"requested_user_info_claims","scopes":"scopes","created_at":"created_at","updated_at":"updated_at"},"indexes":{"oauth_consent_client_id_idx":"oauth_consent_client_id_idx","oauth_consent_user_id_idx":"oauth_consent_user_id_idx"}},"oauth_client_assertion":{"name":"oauth_client_assertion","scope":"global","columns":{"expires_at":"expires_at"},"indexes":{}}}},{"module":"organizations","step":2,"tables":{"organization":{"name":"organization","scope":"global","columns":{"name":"name","slug":"slug","logo":"logo","created_at":"created_at","metadata":"metadata"},"indexes":{"organization_created_at_id_idx":"organization_created_at_id_idx"}},"member":{"name":"member","scope":"organization","columns":{"organization_id":"organization_id","user_id":"user_id","role":"role","created_at":"created_at","app_roles":"app_roles"},"indexes":{"member_organization_id_idx":"member_organization_id_idx","member_user_id_idx":"member_user_id_idx"}},"invitation":{"name":"invitation","scope":"organization","columns":{"organization_id":"organization_id","email":"email","role":"role","status":"status","expires_at":"expires_at","created_at":"created_at","inviter_id":"inviter_id","app_roles":"app_roles"},"indexes":{"invitation_organization_id_idx":"invitation_organization_id_idx","invitation_email_idx":"invitation_email_idx"}}}},{"module":"personal_access_tokens","step":1,"tables":{"personal_access_token":{"name":"personal_access_token","scope":"global","columns":{"user_id":"user_id","name":"name","token_hash":"token_hash","role":"role","created_at":"created_at","expires_at":"expires_at","last_used_at":"last_used_at","organization_id":"organization_id"},"indexes":{"personal_access_token_user_id_idx":"personal_access_token_user_id_idx"}}}},{"module":"platform_devices","step":1,"tables":{"refused_account":{"name":"refused_account","scope":"global","columns":{"provider_id":"provider_id","account_id":"account_id","user_id":"user_id","created_at":"created_at"},"indexes":{"refused_account_user_id_idx":"refused_account_user_id_idx"}},"device_session":{"name":"device_session","scope":"global","columns":{"session_id":"session_id","account_id":"account_id","created_at":"created_at"},"indexes":{"device_session_account_id_idx":"device_session_account_id_idx"}}}}],"archived":[]},"organizations":{"everOn":false,"defaultOrganization":null}}'::jsonb, true, 'db9145c2edb17c42ecf12bd76d4603d426624d32cafd35844e4ad21556f59207', clock_timestamp(), null;
