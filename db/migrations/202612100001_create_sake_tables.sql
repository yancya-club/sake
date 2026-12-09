CREATE TABLE IF NOT EXISTS public.sake_bottles (
  id bigserial PRIMARY KEY,
  slug text NOT NULL UNIQUE,
  name text NOT NULL,
  kana text,
  brewery text NOT NULL,
  prefecture text NOT NULL DEFAULT '島根県',
  municipality text,
  category text NOT NULL DEFAULT '純米酒',
  brew_year text,
  rice text,
  polishing_ratio integer CHECK (polishing_ratio IS NULL OR (polishing_ratio BETWEEN 1 AND 100)),
  abv numeric(4, 1) CHECK (abv IS NULL OR (abv > 0 AND abv <= 30)),
  smv numeric(4, 1),
  acidity numeric(3, 1),
  amino_acidity numeric(3, 1),
  yeast text,
  volume_ml integer NOT NULL DEFAULT 1800 CHECK (volume_ml > 0),
  bottled_ym text,
  status text NOT NULL DEFAULT 'sealed' CHECK (status IN ('sealed', 'opened', 'empty')),
  quantity integer NOT NULL DEFAULT 1 CHECK (quantity >= 0),
  remaining_pct integer NOT NULL DEFAULT 100 CHECK (remaining_pct BETWEEN 0 AND 100),
  location text NOT NULL DEFAULT '地下セラー',
  serving_temp text,
  front_image_path text,
  back_image_path text,
  label_notes text,
  tasting_notes text,
  private_notes text,
  purchase_price_jpy integer CHECK (purchase_price_jpy IS NULL OR purchase_price_jpy >= 0),
  acquired_on date,
  opened_on date,
  finished_on date,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_sake_bottles_status ON public.sake_bottles (status);
CREATE INDEX IF NOT EXISTS idx_sake_bottles_brewery ON public.sake_bottles (brewery);
CREATE INDEX IF NOT EXISTS idx_sake_bottles_prefecture ON public.sake_bottles (prefecture);

CREATE TABLE IF NOT EXISTS public.tasting_logs (
  id bigserial PRIMARY KEY,
  bottle_id bigint NOT NULL REFERENCES public.sake_bottles(id) ON DELETE CASCADE,
  event_type text NOT NULL CHECK (event_type IN ('acquired', 'opened', 'tasted', 'finished', 'note')),
  temperature text,
  rating smallint CHECK (rating IS NULL OR rating BETWEEN 1 AND 5),
  comment text NOT NULL,
  logged_on date NOT NULL DEFAULT CURRENT_DATE,
  created_at timestamptz NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_tasting_logs_bottle_id ON public.tasting_logs (bottle_id, logged_on DESC, id DESC);

GRANT SELECT ON public.sake_bottles, public.tasting_logs TO sqlql_reader;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.sake_bottles, public.tasting_logs TO sqlql_writer;
GRANT USAGE, SELECT ON SEQUENCE public.sake_bottles_id_seq, public.tasting_logs_id_seq TO sqlql_writer;
