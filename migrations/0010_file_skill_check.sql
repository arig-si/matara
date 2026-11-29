ALTER TABLE files
  ADD COLUMN skill_check text CHECK (skill_check IN ('passed','refused')),
  ADD COLUMN skill_refusal_code text,
  ADD COLUMN skill_refusal text,
  ADD CHECK ((skill_check = 'refused') = (skill_refusal_code IS NOT NULL AND skill_refusal IS NOT NULL)),
  ADD CHECK (skill_check IS NOT NULL OR skill_refusal_code IS NULL);
