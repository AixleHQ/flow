package storage

import (
	"context"
	"errors"
	"net/http"

	"github.com/aws/aws-sdk-go-v2/aws"
	awshttp "github.com/aws/aws-sdk-go-v2/aws/transport/http"
	awsconfig "github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/service/s3"
	"github.com/aws/aws-sdk-go-v2/service/s3/types"
)

// S3 is a store on a bucket prefix.
type S3 struct {
	client *s3.Client
	bucket string
	prefix string
}

// NewS3 returns a store on bucket under prefix (may be empty), with the SDK's default
// credential chain, so a pod's IRSA role works with no keys in the environment.
// endpoint, when set, is an S3-compatible service addressed path-style (MinIO).
func NewS3(ctx context.Context, bucket, region, prefix, endpoint string) (*S3, error) {
	cfg, err := awsconfig.LoadDefaultConfig(ctx, awsconfig.WithRegion(region))
	if err != nil {
		return nil, err
	}
	client := s3.NewFromConfig(cfg, func(o *s3.Options) {
		if endpoint != "" {
			o.BaseEndpoint = aws.String(endpoint)
			o.UsePathStyle = true
		}
	})
	return NewS3WithClient(client, bucket, prefix), nil
}

// NewS3WithClient returns a store using client.
func NewS3WithClient(client *s3.Client, bucket, prefix string) *S3 {
	return &S3{client: client, bucket: bucket, prefix: prefix}
}

// Open implements Store. A key the role may not read answers 403 from S3 when the
// role cannot list the bucket; it is a missing file all the same.
func (s *S3) Open(ctx context.Context, key string) (Object, error) {
	if s.prefix != "" {
		key = s.prefix + "/" + key
	}
	out, err := s.client.GetObject(ctx, &s3.GetObjectInput{Bucket: aws.String(s.bucket), Key: aws.String(key)})
	if err != nil {
		var noKey *types.NoSuchKey
		var resp *awshttp.ResponseError
		if errors.As(err, &noKey) ||
			(errors.As(err, &resp) && (resp.HTTPStatusCode() == http.StatusNotFound || resp.HTTPStatusCode() == http.StatusForbidden)) {
			return Object{}, ErrNotFound
		}
		return Object{}, err
	}
	size := int64(-1)
	if out.ContentLength != nil {
		size = *out.ContentLength
	}
	return Object{Body: out.Body, Size: size}, nil
}
