-- WARNING: This schema is for context only and is not meant to be run.
-- Table order and constraints may not be valid for execution.

CREATE TABLE public.sources (
  id bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  name text NOT NULL,
  url text,
  retrieved_on date,
  CONSTRAINT sources_pkey PRIMARY KEY (id)
);
CREATE TABLE public.hospitals (
  id text NOT NULL,
  name_en text NOT NULL,
  name_ta text,
  lat double precision NOT NULL CHECK (lat >= '-90'::integer::double precision AND lat <= 90::double precision),
  lon double precision NOT NULL CHECK (lon >= '-180'::integer::double precision AND lon <= 180::double precision),
  address text,
  ownership text CHECK (ownership = ANY (ARRAY['gov'::text, 'private'::text])),
  phone text,
  is_emergency boolean DEFAULT false,
  coords_checked boolean DEFAULT false,
  source_id bigint,
  updated_on date,
  CONSTRAINT hospitals_pkey PRIMARY KEY (id),
  CONSTRAINT hospitals_source_id_fkey FOREIGN KEY (source_id) REFERENCES public.sources(id)
);
CREATE TABLE public.designations (
  id bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  hospital_id text NOT NULL,
  scheme text NOT NULL,
  level integer CHECK (level = ANY (ARRAY[1, 2, 3])),
  order_ref text,
  effective_on date,
  source_id bigint,
  CONSTRAINT designations_pkey PRIMARY KEY (id),
  CONSTRAINT designations_hospital_id_fkey FOREIGN KEY (hospital_id) REFERENCES public.hospitals(id),
  CONSTRAINT designations_source_id_fkey FOREIGN KEY (source_id) REFERENCES public.sources(id)
);
CREATE TABLE public.hospital_exceptions (
  id bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  hospital_id text NOT NULL,
  capability text NOT NULL,
  from_ts timestamp with time zone,
  until_ts timestamp with time zone NOT NULL,
  note text,
  reported_by text,
  reported_at timestamp with time zone DEFAULT now(),
  CONSTRAINT hospital_exceptions_pkey PRIMARY KEY (id),
  CONSTRAINT hospital_exceptions_hospital_id_fkey FOREIGN KEY (hospital_id) REFERENCES public.hospitals(id)
);
CREATE TABLE public.hospital_outcomes (
  id bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  hospital_id text NOT NULL,
  capability text,
  accepted boolean,
  reason text,
  occurred_on date,
  source_id bigint,
  CONSTRAINT hospital_outcomes_pkey PRIMARY KEY (id),
  CONSTRAINT hospital_outcomes_hospital_id_fkey FOREIGN KEY (hospital_id) REFERENCES public.hospitals(id),
  CONSTRAINT hospital_outcomes_source_id_fkey FOREIGN KEY (source_id) REFERENCES public.sources(id)
);
CREATE TABLE public.corridors (
  id text NOT NULL,
  name text NOT NULL,
  geojson jsonb,
  CONSTRAINT corridors_pkey PRIMARY KEY (id)
);
CREATE TABLE public.demand_points (
  id text NOT NULL,
  corridor_id text NOT NULL,
  km double precision NOT NULL,
  direction text,
  lat double precision NOT NULL CHECK (lat >= '-90'::integer::double precision AND lat <= 90::double precision),
  lon double precision NOT NULL CHECK (lon >= '-180'::integer::double precision AND lon <= 180::double precision),
  black_spot text,
  CONSTRAINT demand_points_pkey PRIMARY KEY (id),
  CONSTRAINT demand_points_corridor_id_fkey FOREIGN KEY (corridor_id) REFERENCES public.corridors(id)
);
CREATE TABLE public.travel_times (
  from_id text NOT NULL,
  hospital_id text NOT NULL,
  seconds integer NOT NULL CHECK (seconds >= 0),
  metres integer NOT NULL CHECK (metres >= 0),
  osm_date date,
  CONSTRAINT travel_times_pkey PRIMARY KEY (from_id, hospital_id),
  CONSTRAINT travel_times_from_id_fkey FOREIGN KEY (from_id) REFERENCES public.demand_points(id),
  CONSTRAINT travel_times_hospital_id_fkey FOREIGN KEY (hospital_id) REFERENCES public.hospitals(id)
);
CREATE TABLE public.rule_sets (
  version text NOT NULL,
  body jsonb NOT NULL,
  status text CHECK (status = ANY (ARRAY['draft'::text, 'approved'::text])),
  approved_by uuid,
  approved_on timestamp with time zone,
  CONSTRAINT rule_sets_pkey PRIMARY KEY (version),
  CONSTRAINT rule_sets_approved_by_fkey FOREIGN KEY (approved_by) REFERENCES auth.users(id)
);
CREATE TABLE public.gap_results (
  id bigint GENERATED ALWAYS AS IDENTITY NOT NULL,
  demand_point_id text NOT NULL,
  category text NOT NULL,
  period text NOT NULL,
  emergency_id text,
  suitable_id text,
  gap_min double precision CHECK (gap_min IS NULL OR gap_min >= 0::double precision),
  run_id uuid,
  CONSTRAINT gap_results_pkey PRIMARY KEY (id),
  CONSTRAINT gap_results_demand_point_id_fkey FOREIGN KEY (demand_point_id) REFERENCES public.demand_points(id),
  CONSTRAINT gap_results_emergency_id_fkey FOREIGN KEY (emergency_id) REFERENCES public.hospitals(id),
  CONSTRAINT gap_results_suitable_id_fkey FOREIGN KEY (suitable_id) REFERENCES public.hospitals(id)
);
CREATE TABLE public.case_events (
  case_id uuid NOT NULL,
  seq integer NOT NULL,
  ts timestamp with time zone DEFAULT now(),
  type text NOT NULL,
  payload jsonb,
  CONSTRAINT case_events_pkey PRIMARY KEY (case_id, seq)
);
CREATE TABLE public.transfer_reports (
  district text NOT NULL,
  month date NOT NULL,
  transfers integer NOT NULL DEFAULT 0 CHECK (transfers >= 0),
  source_id bigint,
  CONSTRAINT transfer_reports_pkey PRIMARY KEY (district, month),
  CONSTRAINT transfer_reports_source_id_fkey FOREIGN KEY (source_id) REFERENCES public.sources(id)
);
CREATE TABLE public.profiles (
  id uuid NOT NULL,
  username text UNIQUE,
  role text NOT NULL DEFAULT 'admin'::text CHECK (role = ANY (ARRAY['admin'::text, 'reviewer'::text, 'viewer'::text])),
  created_at timestamp with time zone DEFAULT now(),
  CONSTRAINT profiles_pkey PRIMARY KEY (id),
  CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id)
);