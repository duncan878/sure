class Receipt::PotentialDuplicates
  def self.counts_for(receipts:, visible_scope:)
    signatures = receipts.filter_map do |receipt|
      blob = receipt.file.blob
      [ receipt.id, blob.checksum, blob.byte_size ] if blob&.checksum.present?
    end
    return {} if signatures.empty?

    counts = visible_scope.joins(file_attachment: :blob)
      .where(active_storage_blobs: { checksum: signatures.map { |_, checksum, _| checksum }.uniq })
      .group("active_storage_blobs.checksum", "active_storage_blobs.byte_size")
      .count

    signatures.to_h do |id, checksum, byte_size|
      [ id, [ counts.fetch([ checksum, byte_size ], 0) - 1, 0 ].max ]
    end
  end

  def self.same_file_as(scope:, receipt:)
    blob = receipt&.file&.blob
    return scope.none if blob&.checksum.blank?

    scope.joins(file_attachment: :blob)
      .where(active_storage_blobs: { checksum: blob.checksum, byte_size: blob.byte_size })
  end
end
